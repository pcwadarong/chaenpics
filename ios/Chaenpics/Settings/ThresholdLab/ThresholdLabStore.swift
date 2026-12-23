#if DEBUG
import Foundation

/// 기준값 실험실의 답. 앱 샌드박스의 SQLite 파일 하나에만 둔다. 서버로 보내지 않고 사진도 담지 않는다.
/// 한 줄에 사진 앱 id 두 개(얼굴이면 순번까지), 거리, 답이 있다. 같은 쌍에 다시 답하면 새 답으로 바꾼다.
///
/// 분석 장부(`AnalysisLedger`)와 달리 읽지 못해도 파일을 지우지 않는다. 사람이 하나씩 누른 답이라 다시 계산할 수 없다.
actor ThresholdLabStore {
    nonisolated let file: URL
    private var database: SQLiteDatabase?
    /// 테스트가 저장을 붙잡아 두는 데 쓴다. 저장하기 직전에 부른다.
    private let beforeSave: (@Sendable () async -> Void)?

    init(file: URL, beforeSave: (@Sendable () async -> Void)? = nil) {
        self.file = file
        self.beforeSave = beforeSave
    }

    /// 서버 캐시와 따로 둔다. 다른 서버로 바꿔 캐시를 지워도 답은 남는다(사진 앱의 사진이라 서버와 상관없다).
    static let standard = ThresholdLabStore(
        file: URL.applicationSupportDirectory.appending(path: "ThresholdLab/answers.sqlite")
    )

    /// 그 종류를 지금 계산 버전으로 답한 것. 거리 순이다.
    func answers(_ kind: ThresholdLabKind) throws -> [ThresholdLabAnswer] {
        try open().rows(
            """
            SELECT a_id, a_face, b_id, b_face, distance, same FROM answers
            WHERE kind = ? AND version = ? ORDER BY CAST(distance AS REAL), a_id, a_face, b_id, b_face
            """,
            .text(kind.rawValue), .text(kind.version), columns: 6
        ).compactMap { row in
            let text = row.map { String(decoding: $0, as: UTF8.self) }
            guard let aFace = Int(text[1]), let bFace = Int(text[3]), let distance = Double(text[4]) else { return nil }
            let pair = ThresholdLabPair(
                ThresholdLabItem(assetId: text[0], face: aFace < 0 ? nil : aFace),
                ThresholdLabItem(assetId: text[2], face: bFace < 0 ? nil : bFace),
                distance: distance
            )
            return ThresholdLabAnswer(pair: pair, same: text[5] == "1")
        }
    }

    func save(_ answer: ThresholdLabAnswer, kind: ThresholdLabKind) async throws {
        await beforeSave?()
        let pair = answer.pair
        // 거리는 글자로 둔다(`SQLiteDatabase`가 실수를 받지 않는다). 17자리면 Double이 그대로 돌아온다.
        try open().run(
            """
            INSERT OR REPLACE INTO answers (kind, version, a_id, a_face, b_id, b_face, distance, same)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            .text(kind.rawValue), .text(kind.version), .text(pair.a.assetId), .integer(pair.a.face ?? -1),
            .text(pair.b.assetId), .integer(pair.b.face ?? -1), .text(String(format: "%.17g", locale: Locale(identifier: "en_US_POSIX"), pair.distance)),
            .integer(answer.same ? 1 : 0)
        )
    }

    /// 방금 고른 답을 취소한다. 그 쌍은 다시 답할 수 있다.
    func remove(_ pair: ThresholdLabPair, kind: ThresholdLabKind) throws {
        try open().run(
            "DELETE FROM answers WHERE kind = ? AND version = ? AND a_id = ? AND a_face = ? AND b_id = ? AND b_face = ?",
            .text(kind.rawValue), .text(kind.version), .text(pair.a.assetId), .integer(pair.a.face ?? -1),
            .text(pair.b.assetId), .integer(pair.b.face ?? -1)
        )
    }

    private func open() throws -> SQLiteDatabase {
        if let database { return database }
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // 답에 사진 앱 id가 있어 iCloud와 컴퓨터 백업에서 폴더째 뺀다. 빼지 않으면 백업을 타고 폰 밖으로 나간다.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let database = try SQLiteDatabase(path: file.path(percentEncoded: false))
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS answers (
              kind TEXT NOT NULL, version TEXT NOT NULL,
              a_id TEXT NOT NULL, a_face INTEGER NOT NULL, b_id TEXT NOT NULL, b_face INTEGER NOT NULL,
              distance TEXT NOT NULL, same INTEGER NOT NULL,
              PRIMARY KEY (kind, version, a_id, a_face, b_id, b_face)
            )
            """
        )
        self.database = database
        return database
    }
}
#endif
