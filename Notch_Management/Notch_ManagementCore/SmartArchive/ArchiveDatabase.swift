import Foundation
import SQLite3

// MARK: - Smart Archive — SQLite 연결
//
// 시스템 SQLite3(외부 패키지 없음). 연결 하나를 직렬 큐 하나로만 쓴다 — 모든 문장은 `perform`/`transaction` 안에서 실행된다.
// WAL, 외래 키, busy timeout. 스키마 버전은 `PRAGMA user_version`(ArchiveSchema)이 관리한다.

nonisolated enum ArchiveSQLValue: Sendable, Equatable {
    case null
    case int(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    init(_ value: String?) { self = value.map { .text($0) } ?? .null }
    init(_ value: Double?) { self = value.map { .real($0) } ?? .null }
    init(_ value: Int64?) { self = value.map { .int($0) } ?? .null }
    init(_ value: Int?) { self = value.map { .int(Int64($0)) } ?? .null }
    init(_ value: Data?) { self = value.map { .blob($0) } ?? .null }
    init(_ value: Date?) { self = value.map { .real($0.timeIntervalSince1970) } ?? .null }
    init(_ value: Bool) { self = .int(value ? 1 : 0) }
}

nonisolated struct ArchiveDBError: Error, CustomStringConvertible, Equatable {
    let code: Int32
    let message: String
    var description: String { "SQLite \(code): \(message)" }
}

/// 결과 한 행 — 열 이름으로 읽는다.
nonisolated struct ArchiveRow: Sendable {
    let columns: [String: ArchiveSQLValue]

    subscript(_ name: String) -> ArchiveSQLValue { columns[name] ?? .null }

    func string(_ name: String) -> String? {
        if case .text(let value) = self[name] { return value }
        return nil
    }

    func int(_ name: String) -> Int64? {
        switch self[name] {
        case .int(let value): return value
        case .real(let value): return Int64(value)
        default: return nil
        }
    }

    func double(_ name: String) -> Double? {
        switch self[name] {
        case .real(let value): return value
        case .int(let value): return Double(value)
        default: return nil
        }
    }

    func date(_ name: String) -> Date? { double(name).map(Date.init(timeIntervalSince1970:)) }

    func data(_ name: String) -> Data? {
        if case .blob(let value) = self[name] { return value }
        return nil
    }
}

nonisolated final class ArchiveDatabase: @unchecked Sendable {
    /// nil이면 메모리 DB(테스트).
    let url: URL?
    private var handle: OpaquePointer?
    private let queue = DispatchQueue(label: "app.notch.archive.db")
    private let queueKey = DispatchSpecificKey<UInt8>()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL?) throws {
        self.url = url
        queue.setSpecific(key: queueKey, value: 1)
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let path = url?.path ?? ":memory:"
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(db)
            throw ArchiveDBError(code: SQLITE_CANTOPEN, message: message)
        }
        handle = db
        try perform { db in
            if url != nil { try db.execute("PRAGMA journal_mode=WAL") }
            try db.execute("PRAGMA foreign_keys=ON")
            try db.execute("PRAGMA busy_timeout=3000")
        }
        if let url { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    /// 직렬 큐에서 실행한다. 같은 큐 안에서 다시 불러도 교착하지 않는다.
    func perform<T>(_ body: (ArchiveDatabase) throws -> T) throws -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return try body(self) }
        return try queue.sync { try body(self) }
    }

    /// BEGIN IMMEDIATE … COMMIT. 오류가 나면 ROLLBACK하고 다시 던진다.
    /// 이미 트랜잭션 안이면 SAVEPOINT로 겹친다(v0.1.2_B3 — 모음 나누기처럼 API가 다른 API를 부르는 경우). 안쪽 실패는 안쪽만 되돌리고 다시 던진다.
    func transaction<T>(_ body: (ArchiveDatabase) throws -> T) throws -> T {
        try perform { db in
            if sqlite3_get_autocommit(db.handle) == 0 {
                let name = "nested_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
                try db.execute("SAVEPOINT \(name)")
                do {
                    let result = try body(db)
                    try db.execute("RELEASE \(name)")
                    return result
                } catch {
                    try? db.execute("ROLLBACK TO \(name)")
                    try? db.execute("RELEASE \(name)")
                    throw error
                }
            }
            try db.execute("BEGIN IMMEDIATE")
            do {
                let result = try body(db)
                try db.execute("COMMIT")
                return result
            } catch {
                try? db.execute("ROLLBACK")
                throw error
            }
        }
    }

    // MARK: 문장 실행 (perform 안에서만)

    func execute(_ sql: String, _ params: [ArchiveSQLValue] = []) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(params, to: statement)
        let rc = sqlite3_step(statement)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw lastError(rc) }
    }

    /// 세미콜론으로 구분된 여러 문장(스키마) — 매개변수 없음.
    func executeScript(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &error)
        if rc != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(error)
            throw ArchiveDBError(code: rc, message: message)
        }
    }

    func query(_ sql: String, _ params: [ArchiveSQLValue] = []) throws -> [ArchiveRow] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(params, to: statement)
        var rows: [ArchiveRow] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw lastError(rc) }
            rows.append(row(from: statement))
        }
        return rows
    }

    func scalarInt(_ sql: String, _ params: [ArchiveSQLValue] = []) throws -> Int64 {
        try query(sql, params).first.flatMap { $0.columns.values.first }.flatMap {
            if case .int(let value) = $0 { return value }
            return nil
        } ?? 0
    }

    /// 같은 문장을 여러 행에 — 한 번만 준비한다(대량 삽입).
    func executeBatch(_ sql: String, rows: [[ArchiveSQLValue]]) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        for params in rows {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            try bind(params, to: statement)
            let rc = sqlite3_step(statement)
            guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw lastError(rc) }
        }
    }

    var changes: Int { Int(sqlite3_changes(handle)) }

    var userVersion: Int {
        get { Int((try? scalarInt("PRAGMA user_version")) ?? 0) }
    }

    func setUserVersion(_ version: Int) throws { try execute("PRAGMA user_version = \(version)") }

    // MARK: 내부

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard rc == SQLITE_OK else { throw lastError(rc) }
        return statement
    }

    private func bind(_ params: [ArchiveSQLValue], to statement: OpaquePointer?) throws {
        for (offset, value) in params.enumerated() {
            let index = Int32(offset + 1)
            let rc: Int32
            switch value {
            case .null: rc = sqlite3_bind_null(statement, index)
            case .int(let v): rc = sqlite3_bind_int64(statement, index, v)
            case .real(let v): rc = sqlite3_bind_double(statement, index, v)
            case .text(let v): rc = sqlite3_bind_text(statement, index, v, -1, Self.transient)
            case .blob(let v):
                rc = v.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(v.count), Self.transient) }
            }
            guard rc == SQLITE_OK else { throw lastError(rc) }
        }
    }

    private func row(from statement: OpaquePointer?) -> ArchiveRow {
        var columns: [String: ArchiveSQLValue] = [:]
        for index in 0..<sqlite3_column_count(statement) {
            let name = String(cString: sqlite3_column_name(statement, index))
            switch sqlite3_column_type(statement, index) {
            case SQLITE_INTEGER: columns[name] = .int(sqlite3_column_int64(statement, index))
            case SQLITE_FLOAT: columns[name] = .real(sqlite3_column_double(statement, index))
            case SQLITE_TEXT: columns[name] = .text(String(cString: sqlite3_column_text(statement, index)))
            case SQLITE_BLOB:
                let count = Int(sqlite3_column_bytes(statement, index))
                if let bytes = sqlite3_column_blob(statement, index) {
                    columns[name] = .blob(Data(bytes: bytes, count: count))
                } else {
                    columns[name] = .blob(Data())
                }
            default: columns[name] = .null
            }
        }
        return ArchiveRow(columns: columns)
    }

    private func lastError(_ rc: Int32) -> ArchiveDBError {
        ArchiveDBError(code: rc, message: String(cString: sqlite3_errmsg(handle)))
    }
}
