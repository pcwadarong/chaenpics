import Foundation
import SQLite3

/// SQLite를 쓰는 데 필요한 만큼만 감쌌다. 한 스레드에서만 쓴다(`LibraryCache` 액터 안).
/// 오류에 SQLite의 메시지를 담지 않는다. 메시지에 저장하던 값(사진 정보)이 섞일 수 있다.
final class SQLiteDatabase {
    struct Failure: Error, Equatable {
        let code: Int32
    }

    private var handle: OpaquePointer?

    /// 파일이 없으면 만든다.
    init(path: String) throws {
        let code = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil)
        guard code == SQLITE_OK else {
            sqlite3_close(handle)
            throw Failure(code: code)
        }
    }

    deinit { sqlite3_close(handle) }

    func execute(_ sql: String) throws {
        try check(sqlite3_exec(handle, sql, nil, nil, nil))
    }

    /// 하나라도 실패하면 모두 되돌린다. 받아 둔 캐시가 반쯤 바뀐 채로 남지 않는다.
    func transaction(_ work: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try work()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// `sql`을 `rows`마다 한 번씩 실행한다. 같은 문장을 다시 쓰므로 수만 줄도 빠르다.
    func run(_ sql: String, _ rows: [[Value]]) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        for row in rows {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            for (index, value) in row.enumerated() { try bind(value, at: Int32(index + 1), in: statement) }
            let code = sqlite3_step(statement)
            guard code == SQLITE_DONE || code == SQLITE_ROW else { throw Failure(code: code) }
        }
    }

    func run(_ sql: String, _ values: Value...) throws { try run(sql, [values]) }

    /// 첫 열을 글자나 바이트로 읽는다.
    func column(_ sql: String, _ values: Value...) throws -> [Data] {
        try rows(sql, values, columns: 1).map { $0[0] }
    }

    /// 앞의 `columns`개 열을 글자나 바이트로 읽는다.
    func rows(_ sql: String, _ values: Value..., columns: Int) throws -> [[Data]] {
        try rows(sql, values, columns: columns)
    }

    private func rows(_ sql: String, _ values: [Value], columns: Int) throws -> [[Data]] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() { try bind(value, at: Int32(index + 1), in: statement) }
        var rows: [[Data]] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return rows }
            guard code == SQLITE_ROW else { throw Failure(code: code) }
            rows.append((0..<Int32(columns)).map { column in
                let count = Int(sqlite3_column_bytes(statement, column))
                return count == 0 ? Data() : Data(bytes: sqlite3_column_blob(statement, column), count: count)
            })
        }
    }

    enum Value {
        case text(String)
        case blob(Data)
        case integer(Int)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &statement, nil))
        return statement
    }

    private func bind(_ value: Value, at index: Int32, in statement: OpaquePointer?) throws {
        // 바인드한 값은 실행이 끝날 때까지 SQLite가 복사해 두게 한다.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        switch value {
        case .text(let text): try check(sqlite3_bind_text(statement, index, text, -1, transient))
        case .integer(let number): try check(sqlite3_bind_int64(statement, index, Int64(number)))
        case .blob(let data):
            try check(data.withUnsafeBytes { bytes in
                // 빈 값도 NULL이 아니라 길이 0인 값으로 넣는다.
                sqlite3_bind_blob(statement, index, bytes.baseAddress ?? UnsafeRawPointer(bitPattern: 1), Int32(data.count), transient)
            })
        }
    }

    private func check(_ code: Int32) throws {
        guard code == SQLITE_OK else { throw Failure(code: code) }
    }
}
