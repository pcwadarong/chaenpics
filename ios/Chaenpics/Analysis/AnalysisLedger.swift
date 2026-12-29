import Foundation

/// 사진마다 어느 계산을 어느 버전으로 끝냈는지 적는 장부. 앱을 닫았다 열어도 끝낸 사진은 다시 하지 않는다.
///
/// SQLite 파일 하나에 (사진 id, 단계)마다 한 줄을 둔다. 버전과 계산한 값을 같이 적는다.
/// 폰에서 다시 계산할 수 있는 값이라 서버의 사본처럼 다룬다. 열지 못하거나 모양이 다른 파일은 지우고 새로 만든다(`LibraryCache`와 같다).
/// 읽지 못하면 끝낸 게 없다고 답한다. 다시 계산하는 데 시간이 들 뿐 사진은 그대로다.
actor AnalysisLedger {
    /// 표의 모양이 바뀌면 올린다. 다른 값이 적힌 파일은 지우고 처음부터 계산한다.
    static let schemaVersion = 1

    nonisolated let file: URL
    private var database: SQLiteDatabase?

    init(file: URL) {
        self.file = file
    }

    /// 서버 캐시(`LibraryCache.standardDirectory`) 안에 둔다. 다른 서버를 쓰면 캐시와 함께 지워진다(`LibraryCache.claim`).
    /// 사진 id가 같아도 다른 서버의 사진이라 장부도 같이 버려야 한다. 목데이터는 파일을 따로 둔다.
    /// 같은 파일은 한 장부만 연다. 분석과 정리 탭(`CopyUploader.uploadedMethod`)이 따로 열면, 한쪽이 읽다 실패해 파일을 지울 때 다른 쪽이 쓰던 것까지 사라진다.
    static func standard(for backend: AppBackend) -> AnalysisLedger {
        switch backend {
        case .mock: mockLedger
        case .http: serverLedger
        }
    }

    private static let directory = LibraryCache.standardDirectory.appending(path: "Analysis", directoryHint: .isDirectory)
    private static let mockLedger = AnalysisLedger(file: directory.appending(path: "mock.sqlite"))
    private static let serverLedger = AnalysisLedger(file: directory.appending(path: "server.sqlite"))

    /// `step`을 `version`으로 끝낸 사진. 사진마다 묻지 않고 한 번에 읽는다(2만 장이어도 한 번).
    func done(step: String, version: String) -> Set<Photo.ID> {
        do {
            let rows = try open().column(
                "SELECT photo_id FROM analyses WHERE step = ? AND version = ?", .text(step), .text(version)
            )
            return Set(rows.map { String(decoding: $0, as: UTF8.self) })
        } catch {
            removeAll()
            return []
        }
    }

    /// 장부의 한 줄. `result`는 실패 기록(`AnalysisQueue.failureStep`)만 담고 계산한 값은 비워 둔다.
    struct Entry: Equatable, Sendable {
        let version: String
        let result: Data
    }

    /// `photoIds`의 사진마다 적힌 줄(`[단계: 줄]`). 그 사진들의 줄만 읽는다.
    /// 뒤에서 한 장씩 받아 계산할 때 장부 전체(1만 6천 장 × 계산 수)를 장마다 읽지 않는다. 특징값 같은 큰 값은 읽지 않는다.
    /// 읽지 못하면 끝낸 게 없다고 답한다.
    func steps(of photoIds: [Photo.ID]) -> [Photo.ID: [String: Entry]] {
        do {
            let database = try open()
            var steps: [Photo.ID: [String: Entry]] = [:]
            for start in stride(from: 0, to: photoIds.count, by: 500) {
                let part = photoIds[start..<min(start + 500, photoIds.count)]
                let marks = Array(repeating: "?", count: part.count).joined(separator: ", ")
                let rows = try database.rows(
                    """
                    SELECT photo_id, step, version, CASE WHEN step LIKE '\(AnalysisQueue.failurePrefix)%' THEN result ELSE X'' END
                    FROM analyses WHERE photo_id IN (\(marks))
                    """,
                    part.map { .text($0) }, columns: 4
                )
                for row in rows {
                    steps[String(decoding: row[0], as: UTF8.self), default: [:]][String(decoding: row[1], as: UTF8.self)] =
                        Entry(version: String(decoding: row[2], as: UTF8.self), result: row[3])
                }
            }
            return steps
        } catch {
            return [:]
        }
    }

    /// 한 줄을 지운다. 실패 기록을 계산이 성공한 뒤에 지울 때 쓴다.
    func remove(_ photoId: Photo.ID, step: String) throws {
        try open().run("DELETE FROM analyses WHERE photo_id = ? AND step = ?", .text(photoId), .text(step))
    }

    /// 계산한 값. 그 버전으로 끝내지 않았으면 nil이다.
    func result(for photoId: Photo.ID, step: String, version: String) -> Data? {
        try? open().column(
            "SELECT result FROM analyses WHERE photo_id = ? AND step = ? AND version = ?",
            .text(photoId), .text(step), .text(version)
        ).first
    }

    /// `step`을 `version`으로 끝낸 사진의 값. `photoIds`를 주면 그 사진만, 아니면 모두 읽는다.
    /// 사진마다 묻지 않고 몇백 장씩 한 번에 읽는다. 읽지 못하면 끝낸 게 없다고 답한다.
    func results(step: String, version: String, of photoIds: [Photo.ID]? = nil) -> [Photo.ID: Data] {
        let select = "SELECT photo_id, result FROM analyses WHERE step = ? AND version = ?"
        do {
            let database = try open()
            let rows: [[Data]]
            if let photoIds {
                // SQLite가 한 문장에 받는 값의 수(기본 32,766)보다 한참 작게 나눈다.
                rows = try stride(from: 0, to: photoIds.count, by: 500).flatMap { start in
                    let part = photoIds[start..<min(start + 500, photoIds.count)]
                    let marks = Array(repeating: "?", count: part.count).joined(separator: ", ")
                    // `+step`, `+version`은 (step, version) 색인을 쓰지 않게 한다. 그 색인으로 찾으면 묶음마다 그 단계의 줄을 모두 훑어
                    // 1만 3천 장을 500장씩 읽는 데 300ms가 넘는다. 사진 id의 기본 키로 찾게 둔다.
                    return try database.rows(
                        "SELECT photo_id, result FROM analyses WHERE photo_id IN (\(marks)) AND +step = ? AND +version = ?",
                        part.map { .text($0) } + [.text(step), .text(version)], columns: 2
                    )
                }
            } else {
                rows = try database.rows(select, [.text(step), .text(version)], columns: 2)
            }
            return Dictionary(rows.map { (String(decoding: $0[0], as: UTF8.self), $0[1]) }) { first, _ in first }
        } catch {
            return [:]
        }
    }

    /// `step`을 `version`으로 끝냈는데 `next`는 `nextVersion`(주지 않으면 같은 버전)으로 아직 끝내지 않은 사진과 그 값. 사진 id 순이다.
    /// 계산한 뒤에 따로 하는 일(서버에 올리기)이 남은 사진을 한 번에 찾는다. 읽지 못하면 남은 게 없다고 답한다.
    func results(
        step: String, version: String, notDoneIn next: String, nextVersion: String? = nil
    ) -> [(photoId: Photo.ID, result: Data)] {
        do {
            return try open().rows(
                """
                SELECT a.photo_id, a.result FROM analyses a
                WHERE a.step = ?1 AND a.version = ?2
                  AND NOT EXISTS (SELECT 1 FROM analyses n WHERE n.photo_id = a.photo_id AND n.step = ?3 AND n.version = ?4)
                ORDER BY a.photo_id
                """,
                .text(step), .text(version), .text(next), .text(nextVersion ?? version), columns: 2
            ).map { (String(decoding: $0[0], as: UTF8.self), $0[1]) }
        } catch {
            return []
        }
    }

    /// 끝냈다고 적는다. 다른 버전으로 적힌 줄은 바꾼다.
    func record(_ photoId: Photo.ID, step: String, version: String, result: Data) throws {
        try open().run(
            "INSERT OR REPLACE INTO analyses (photo_id, step, version, result) VALUES (?, ?, ?, ?)",
            .text(photoId), .text(step), .text(version), .blob(result)
        )
    }

    /// 여러 사진을 한 번에 끝냈다고 적는다. 수만 줄이어도 트랜잭션 하나다.
    func record(_ photoIds: [Photo.ID], step: String, version: String, result: Data) throws {
        let database = try open()
        try database.transaction {
            try database.run(
                "INSERT OR REPLACE INTO analyses (photo_id, step, version, result) VALUES (?, ?, ?, ?)",
                photoIds.map { [.text($0), .text(step), .text(version), .blob(result)] }
            )
        }
    }

    /// 사진마다 다른 값을 한 번에 적는다. 트랜잭션 하나다.
    func record(_ rows: [(photoId: Photo.ID, result: Data)], step: String, version: String) throws {
        guard !rows.isEmpty else { return }
        let database = try open()
        try database.transaction {
            try database.run(
                "INSERT OR REPLACE INTO analyses (photo_id, step, version, result) VALUES (?, ?, ?, ?)",
                rows.map { [.text($0.photoId), .text(step), .text(version), .blob($0.result)] }
            )
        }
    }

    /// 파일을 지운다. 다음에 쓸 때 새로 만든다.
    func removeAll() {
        database = nil
        for suffix in ["", "-journal", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(filePath: file.path(percentEncoded: false) + suffix))
        }
    }

    private func open() throws -> SQLiteDatabase {
        if let database { return database }
        do {
            database = try openFile()
        } catch {
            removeAll()
            database = try openFile()
        }
        return database!
    }

    private func openFile() throws -> SQLiteDatabase {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: file.path(percentEncoded: false))
        let row = try database.column("PRAGMA user_version").first ?? Data()
        switch Int(String(decoding: row, as: UTF8.self)) ?? 0 {
        case Self.schemaVersion:
            break
        case 0:
            try database.transaction {
                try database.execute("""
                    CREATE TABLE analyses (
                        photo_id TEXT NOT NULL, step TEXT NOT NULL, version TEXT NOT NULL, result BLOB NOT NULL,
                        PRIMARY KEY (photo_id, step)
                    );
                    CREATE INDEX analyses_done ON analyses (step, version);
                    PRAGMA user_version = \(Self.schemaVersion);
                    """)
            }
        default:
            throw SQLiteDatabase.Failure(code: -1)
        }
        // 한 장 끝날 때마다 적는다. 매번 디스크까지 기다리지 않게 WAL로 둔다. 꺼지면 마지막 몇 장을 다시 할 뿐이다.
        try database.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;")
        return database
    }
}
