// A thin layer over SQLite.

import Foundation
import SQLite3

enum Value: Sendable, Equatable {
    case null, int(Int64), real(Double), text(String)
    static func of(_ s: String) -> Value { .text(s) }
    static func of(_ n: Int) -> Value { .int(Int64(n)) }
    static func of(_ b: Bool) -> Value { .int(b ? 1 : 0) }
    static func of(_ d: Double) -> Value { d.isFinite ? .real(d) : .null }
    var int: Int64 { switch self { case .int(let i): i; case .real(let d): Int64(exactly: d.rounded()) ?? 0; default: 0 } }
    var real: Double { switch self { case .int(let i): Double(i); case .real(let d): d; default: 0 } }
    var text: String { if case .text(let s) = self { s } else { "" } }
}

struct SQLError: Error, CustomStringConvertible { let code: Int32, description: String }

/// One connection. It is used from one thread or queue at a time.
final class SQL: @unchecked Sendable {
    private var db: OpaquePointer?

    init(_ file: URL, write: Bool, make: Bool = false) throws {
        // Also who only reads has to open it so: the files that go with it are made anew by whoever comes first after it was closed.
        let flags = SQLITE_OPEN_READWRITE | (make ? SQLITE_OPEN_CREATE : 0) | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(file.path(percentEncoded: false), &db, flags, nil)
        guard code == SQLITE_OK else { let e = fault(code); sqlite3_close_v2(db); db = nil; throw e }
        sqlite3_busy_timeout(db, 5000)
        try run(write ? "PRAGMA synchronous = NORMAL" : "PRAGMA query_only = ON")
    }
    deinit { sqlite3_close_v2(db) }

    private func fault(_ code: Int32) -> SQLError {
        if code == SQLITE_INTERRUPT { return SQLError(code: code, description: "It took too long and was stopped.") }
        return SQLError(code: code, description: db.map { String(cString: sqlite3_errmsg($0)) } ?? "The database cannot be opened.")
    }

    /// Gives every row to `row`, until that says false. Returns the names of the columns.
    @discardableResult
    func each(_ sql: String, _ args: [Value] = [], reads: Bool = false, _ row: ([Value]) throws -> Bool) throws -> [String] {
        var s: OpaquePointer?, names: [String] = []
        try sql.withCString { text in
            var tail: UnsafePointer<CChar>?
            let code = sqlite3_prepare_v2(db, text, -1, &s, &tail); defer { sqlite3_finalize(s) }
            guard code == SQLITE_OK else { throw fault(code) }
            guard let s else { throw SQLError(code: SQLITE_ERROR, description: "There is no statement.") }
            if let tail, try more(tail) { throw SQLError(code: SQLITE_ERROR, description: "One statement at a time.") }
            if reads, sqlite3_stmt_readonly(s) == 0 { throw SQLError(code: SQLITE_READONLY, description: "This only reads.") }
            guard sqlite3_bind_parameter_count(s) == args.count else { throw SQLError(code: SQLITE_RANGE, description: "The statement has \(sqlite3_bind_parameter_count(s)) parameters, \(args.count) were given.") }
            bind(s, args)
            names = (0..<sqlite3_column_count(s)).map { String(cString: sqlite3_column_name(s, $0)) }
            while true {
                let r = sqlite3_step(s)
                if r == SQLITE_DONE { break }
                guard r == SQLITE_ROW else { throw fault(r) }
                if try !row((0..<Int32(names.count)).map { value(s, $0) }) { break }
            }
        }
        return names
    }
    /// Whether anything but blanks, comments and semicolons follows.
    private func more(_ t: UnsafePointer<CChar>) throws -> Bool {
        var at: UnsafePointer<CChar>? = t
        while let p = at, p.pointee != 0 {
            var s: OpaquePointer?, next: UnsafePointer<CChar>?
            let code = sqlite3_prepare_v2(db, p, -1, &s, &next); defer { sqlite3_finalize(s) }
            if s != nil || code != SQLITE_OK { return true }
            if next == p { return false }; at = next
        }
        return false
    }
    private func bind(_ s: OpaquePointer, _ args: [Value]) {
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case .null: sqlite3_bind_null(s, n)
            case .int(let x): sqlite3_bind_int64(s, n, x)
            case .real(let x): sqlite3_bind_double(s, n, x)
            case .text(let x): sqlite3_bind_text(s, n, x, -1, copy)
            }
        }
    }
    private func value(_ s: OpaquePointer, _ i: Int32) -> Value {
        switch sqlite3_column_type(s, i) {
        case SQLITE_INTEGER: return .int(sqlite3_column_int64(s, i))
        case SQLITE_FLOAT: let d = sqlite3_column_double(s, i); return d.isFinite ? .real(d) : .null
        case SQLITE_TEXT: return .text(String(cString: sqlite3_column_text(s, i)))
        case SQLITE_BLOB: return .text("\(sqlite3_column_bytes(s, i)) bytes")
        default: return .null
        }
    }

    func rows(_ sql: String, _ args: [Value] = []) throws -> [[Value]] { var out: [[Value]] = []; try each(sql, args) { out.append($0); return true }; return out }
    func one(_ sql: String, _ args: [Value] = []) throws -> Value? { var out: Value?; try each(sql, args) { out = $0.first; return false }; return out }
    func run(_ sql: String, _ args: [Value] = []) throws { try each(sql, args) { _ in true } }
    /// Several statements, one after the other.
    func script(_ sql: String) throws {
        try sql.withCString { text in
            var at: UnsafePointer<CChar>? = text
            while let p = at, p.pointee != 0 {
                var s: OpaquePointer?, next: UnsafePointer<CChar>?
                let code = sqlite3_prepare_v2(db, p, -1, &s, &next); defer { sqlite3_finalize(s) }
                guard code == SQLITE_OK else { throw fault(code) }
                if let s {
                    guard sqlite3_bind_parameter_count(s) == 0 else { throw SQLError(code: SQLITE_RANGE, description: "Parameters are for a single statement.") }
                    var r = sqlite3_step(s); while r == SQLITE_ROW { r = sqlite3_step(s) }
                    guard r == SQLITE_DONE else { throw fault(r) }
                }
                if next == p { break }; at = next
            }
        }
    }
    var last: Int64 { sqlite3_last_insert_rowid(db) }
    var changes: Int { Int(sqlite3_total_changes64(db)) }

    /// All of it, or nothing.
    func whole<T>(_ f: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do { let x = try f(); try run("COMMIT"); return x } catch { try? run("ROLLBACK"); throw error }
    }
}
