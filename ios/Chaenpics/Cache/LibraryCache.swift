import Foundation
import SQLite3

/// 서버에서 끝까지 받은 목록(`HTTPLibrary`)을 폰에 남긴다. 서버에 닿지 못할 때 이 값으로 폴더와 사진을 보여준다.
///
/// SQLite 파일 하나에 한 줄에 항목 하나씩 둔다.
/// - 12개 목록과 `/sync`의 토큰을 한 트랜잭션으로 바꾼다. 쓰다 꺼져도 앞의 목록과 앞의 토큰이 그대로 짝으로 남는다.
///   새 토큰에 옛 목록이 붙으면 그 사이의 변경을 다음 `/sync`가 주지 않아 영영 모른다(docs/CACHING.md 9절 "PR 7에서 정한 것").
/// - 이 앱이 쓴 뒤에는 바뀐 사진의 줄만 고친다. 2만 장이면 목록 전체가 18MB쯤이라 별 하나에 다시 쓰지 않는다. 토큰은 그대로다.
/// - 다시 받아 저장할 때도 디스크와 달라진 줄만 다시 쓴다. 자리가 그대로인 목록은 바뀐 줄만, 자리가 바뀐 목록은 통째로 쓴다.
/// - 얼굴 벡터는 목록과 다른 표(`embeddings`)에 얼굴 id마다 하나씩 둔다. 한 번 올라가면 바뀌지 않아 한 번만 받고(docs/CACHING.md 5-2 "얼굴 벡터"),
///   얼굴 하나가 바뀌어도 벡터는 다시 쓰지 않는다. 켤 때(`load`)는 읽지 않고 얼굴을 견줄 때만 읽는다(`faceVectors`).
///
/// 디스크 오류는 화면에 알리지 않는다. 캐시는 서버의 사본이라, 못 쓰면 다음에 서버에서 다시 받는다.
/// 열거나 쓰지 못한 파일은 고쳐 쓰지 않고 지운 뒤 새로 만든다. 남겨 두면 서버에 늘 닿는 동안 저장이 매번 실패한다.
actor LibraryCache {
    /// 줄의 모양이 바뀌면 올린다. 사진 모델(`Photo`)처럼 줄에 담는 모델에 칸을 더해도 올린다. 그대로 두면 칸이 없는 옛 줄을
    /// 다시 받기 전까지 그대로 보인다. 다른 값이 적힌 파일은 지우고 서버에서 다시 받는다. 옮길 수 있는 버전은 `openFile`이 옮긴다.
    /// 2: 태그, 사진의 태그, 메모, 링크, 다시 추천 안 함의 줄에 순번 대신 항목의 키를 둔다(`RowKey`). 쓰기의 답으로 그 줄만 고친다.
    /// 3: 사진 줄에 `edit_json`, `edited_from_id`를 둔다. 전에 받은 줄에는 없어서, 다시 받기 전까지 편집한 사진이 원본으로 보인다.
    /// 4: 얼굴 줄에서 벡터를 빼 `embeddings` 표에 두고, 얼굴 줄의 키를 얼굴 id로 둔다. 3인 파일은 벡터까지 옮겨 써서 다시 받지 않는다.
    /// 5: 사진 줄에 `taken_at_from_exif`를 둔다. `/sync`는 바뀐 사진만 줘서 그대로인 사진에는 이 값이 오지 않는다.
    ///    3, 4인 파일은 줄과 벡터를 두고 토큰만 지워, 다음에 받을 때 목록 전체를 한 번 받고 달라진 줄만 다시 쓴다. 벡터는 다시 받지 않는다.
    static let schemaVersion = 5

    nonisolated let directory: URL
    private var database: SQLiteDatabase?
    /// 디스크에 있는 목록. 목록마다 이것과 비교해 달라진 것만 다시 쓴다. 디스크와 같은지 모르면 nil이고, 그때는 모두 쓴다.
    private var saved: HTTPLibrary?
    /// 버전 3 파일을 옮기다 디스크가 모자라거나 읽고 쓰지 못해 멈췄다. 파일은 버전 3 그대로 멀쩡하다.
    /// 이번 실행은 캐시 없이 가고 파일에 아무것도 쓰지 않는다. 다음에 켤 때 다시 옮긴다.
    private var isMoveDeferred = false
    /// 파일을 지운 횟수(`removeAll`). 늘었으면 디스크의 벡터도 없다. 디스크에 있다고 알던 벡터를 다시 받게 한다.
    private(set) var fileResets = 0

    init(directory: URL) {
        self.directory = directory
    }

    /// 백업에서 빠지는 `Application Support/LibraryCache`. 사진 정보라 iCloud 백업에 두지 않는다(`claim`).
    static let standardDirectory = URL.applicationSupportDirectory.appending(path: "LibraryCache", directoryHint: .isDirectory)
    static let standard = LibraryCache(directory: standardDirectory)

    private var fileURL: URL { directory.appending(path: "library.sqlite") }

    /// 디스크에 둔 목록. 없거나, 모양이 다르거나, 읽지 못하면 파일을 지우고 nil이다.
    func load() -> HTTPLibrary? {
        do {
            guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else { return nil }
            let database = try open()
            guard let revision = try database.column("SELECT value FROM meta WHERE key = 'revision'").first else { return nil }
            func list<Item: Decodable>(_ name: List, as _: Item.Type = Item.self) throws -> [Item] {
                let rows = try database.column("SELECT json FROM items WHERE list = ? ORDER BY seq", .text(name.rawValue))
                // 줄마다 따로 풀지 않고 배열 하나로 묶어 한 번에 푼다.
                var array = Data("[".utf8)
                for (index, row) in rows.enumerated() {
                    if index > 0 { array.append(contentsOf: Data(",".utf8)) }
                    array.append(row)
                }
                array.append(contentsOf: Data("]".utf8))
                return try APIClient.decoder.decode([Item].self, from: array)
            }
            let library = HTTPLibrary(
                faces: try list(.faces),
                hidden: try list(.hidden),
                dismissed: try list(.dismissed, as: DismissedRow.self).map(\.item),
                photoTags: try list(.photoTags),
                memos: try list(.memos),
                links: try list(.links),
                similarMembers: try list(.similarMembers),
                similarGroups: try list(.similarGroups),
                tags: try list(.tags),
                photos: try list(.photos),
                trashed: try list(.trashed, as: TrashRow.self).map(\.item),
                folders: try list(.folders),
                revision: String(decoding: revision, as: UTF8.self)
            )
            saved = library
            return library
        } catch is MoveDeferred {
            return nil
        } catch {
            removeAll()
            return nil
        }
    }

    /// 목록과 그 목록을 맞춘 `/sync`의 토큰(`syncPoint`)을 한 트랜잭션으로 바꾼다. 쓰다 실패하면 앞의 목록과 토큰이 그대로 남는다.
    /// 목록이 디스크와 같으면 토큰만 바꾸고 false다. 토큰이 nil이면(`/sync`가 없는 옛 서버) 남은 토큰을 지운다.
    /// 쓰지 못하면 파일을 지우고 한 번 더 새로 쓴다. 그래도 못 쓰면 파일 없이 false다. 다음에 받을 때 다시 한다.
    @discardableResult
    func save(_ library: HTTPLibrary, syncPoint: SyncPoint? = nil) -> Bool {
        guard library != saved else {
            // 목록이 디스크와 같으니 새 토큰이 가리키는 변경은 모두 디스크에 있다. 토큰만 바꿔도 짝이 맞는다.
            do {
                let database = try open()
                try database.transaction { try Self.writeSyncPoint(syncPoint, in: database) }
            } catch {
                // 못 바꾸면 앞의 토큰이 남는다. 앞의 토큰 뒤의 변경을 다음 `/sync`가 다시 준다.
            }
            return false
        }
        do {
            try write(library, over: saved, syncPoint: syncPoint)
        } catch is MoveDeferred {
            return false
        } catch {
            removeAll()
            do {
                try write(library, over: nil, syncPoint: syncPoint)
            } catch {
                removeAll()
                return false
            }
        }
        saved = library
        return true
    }

    /// 디스크의 목록과 짝인 토큰. 토큰을 적지 않은 옛 캐시나 옛 서버의 캐시면 nil이다.
    func syncPoint() -> SyncPoint? {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)),
              let database = try? open(),
              let token = try? database.column("SELECT value FROM meta WHERE key = 'sync_token'").first,
              let fullAt = try? database.column("SELECT value FROM meta WHERE key = 'full_at'").first,
              let seconds = Double(String(decoding: fullAt, as: UTF8.self))
        else { return nil }
        return SyncPoint(token: String(decoding: token, as: UTF8.self), fullAt: Date(timeIntervalSince1970: seconds))
    }

    private static func writeSyncPoint(_ point: SyncPoint?, in database: SQLiteDatabase) throws {
        guard let point else {
            try database.run("DELETE FROM meta WHERE key IN ('sync_token', 'full_at')")
            return
        }
        try database.run("INSERT OR REPLACE INTO meta (key, value) VALUES ('sync_token', ?)", .text(point.token))
        try database.run(
            "INSERT OR REPLACE INTO meta (key, value) VALUES ('full_at', ?)", .text(String(point.fullAt.timeIntervalSince1970))
        )
    }

    /// `previous`(디스크에 있는 값)와 다른 줄만 고친다. `previous`가 nil이면 모두 쓴다.
    /// 키가 있는 목록은 자리가 그대로면(있던 줄의 순서가 같고 새 줄은 앞이나 뒤에만 붙음) 바뀐 줄만 고친다. `/sync`를 넣은 목록이 이 모양이다
    /// (`HTTPLibrary.applying(_:)`). 1만 6천 장에서 사진 한 장이 바뀌었다고 사진 줄을 모두 다시 쓰면 1초 넘게 걸린다.
    /// 자리가 바뀌었거나 키가 없는 목록(숨김, 비슷한 사진 묶음)은 지금처럼 목록째 다시 쓴다.
    /// 얼굴이 바뀌면 목록에서 빠진 얼굴의 벡터도 지운다. 벡터는 얼굴 줄과 같은 트랜잭션에서 지운다.
    private func write(_ library: HTTPLibrary, over previous: HTTPLibrary?, syncPoint: SyncPoint?) throws {
        let database = try open()
        let encoder = APIClient.encoder
        var writes: [RowWrite] = []
        func whole<Item: Equatable & Encodable>(
            _ name: List, _ items: [Item], was: [Item]?, key: (Item) -> String? = { _ in nil }
        ) throws {
            guard items != was else { return }
            writes.append(.list(name, try items.enumerated().map { index, item in
                [.text(name.rawValue), .text(key(item) ?? String(index)), .integer(index), .blob(try encoder.encode(item))]
            }))
        }
        func keyed<Item: Equatable & Encodable>(_ name: List, _ items: [Item], was: [Item]?, key: (Item) -> String) throws {
            guard items != was else { return }
            guard let was, let diff = KeyedDiff(items, was: was, key: key) else { return try whole(name, items, was: nil, key: key) }
            writes += diff.removed.map { .delete(name, key: $0) }
            writes += try diff.updated.map { .update(name, key: key($0), json: try encoder.encode($0)) }
            writes += try diff.back.map { .insert(name, key: key($0), json: try encoder.encode($0), atFront: false) }
            // 맨 앞에 하나씩 넣으므로 뒤에서부터 넣어야 목록의 순서대로 앞에 선다.
            writes += try diff.front.reversed().map { .insert(name, key: key($0), json: try encoder.encode($0), atFront: true) }
        }
        try keyed(.faces, library.faces, was: previous?.faces) { $0.id }
        try whole(.hidden, library.hidden, was: previous?.hidden)
        try keyed(.photoTags, library.photoTags, was: previous?.photoTags, key: RowKey.photoTag)
        try keyed(.memos, library.memos, was: previous?.memos, key: RowKey.memo)
        try keyed(.links, library.links, was: previous?.links, key: RowKey.link)
        try whole(.similarMembers, library.similarMembers, was: previous?.similarMembers)
        try whole(.similarGroups, library.similarGroups, was: previous?.similarGroups)
        try keyed(.tags, library.tags, was: previous?.tags) { $0.id }
        try keyed(.photos, library.photos, was: previous?.photos) { $0.id }
        try keyed(.folders, library.folders, was: previous?.folders) { $0.id }
        let dismissed = library.dismissed.map(DismissedRow.init)
        try keyed(.dismissed, dismissed, was: previous?.dismissed.map(DismissedRow.init)) { RowKey.dismissed($0.kind, $0.targetId) }
        let trashed = library.trashed.map(TrashRow.init)
        try keyed(.trashed, trashed, was: previous?.trashed.map(TrashRow.init)) { $0.photo.id }
        try database.transaction {
            if previous == nil { try database.execute("DELETE FROM items") }
            for write in writes {
                switch write {
                case .list(let list, let rows):
                    try database.run("DELETE FROM items WHERE list = ?", .text(list.rawValue))
                    try database.run("INSERT OR REPLACE INTO items (list, key, seq, json) VALUES (?, ?, ?, ?)", rows)
                case .delete(let list, let key):
                    try database.run("DELETE FROM items WHERE list = ? AND key = ?", .text(list.rawValue), .text(key))
                case .update(let list, let key, let json):
                    try database.run("UPDATE items SET json = ? WHERE list = ? AND key = ?", .blob(json), .text(list.rawValue), .text(key))
                case .insert(let list, let key, let json, let atFront):
                    try upsert(list, key: key, json: json, atFront: atFront, in: database)
                }
            }
            if library.faces != previous?.faces { try Self.removeOrphanVectors(in: database) }
            try database.run("INSERT OR REPLACE INTO meta (key, value) VALUES ('revision', ?)", .text(library.revision))
            try Self.writeSyncPoint(syncPoint, in: database)
        }
    }

    /// 목록에 없는 얼굴의 벡터를 지운다. 얼굴 정보라 지운 얼굴의 것을 남기지 않는다.
    private static func removeOrphanVectors(in database: SQLiteDatabase) throws {
        try database.run(
            "DELETE FROM embeddings WHERE id NOT IN (SELECT key FROM items WHERE list = ?)", .text(List.faces.rawValue)
        )
    }

    /// 이 앱이 쓴 뒤 서버가 답으로 준 값을 넣는다. 메모리의 `HTTPLibrary.applying(_:)`과 같은 자리에 둔다.
    /// `revision`은 그대로 둔다. 서버의 새 `revision`은 쓰기의 답에 없어서, 다음에 받기 전까지는 디스크가 서버와 같은지 모른다.
    /// 디스크와 같은 값(`saved`)을 알면 휴지통 줄은 그 값에 패치를 넣은 결과로 쓰고, 다음 저장의 비교 기준도 그 결과로 둔다.
    /// 얼굴은 이름이 바뀐 얼굴의 줄만 고친다. 벡터는 건드리지 않는다.
    /// 인물 탭에서 숨긴 것, 비슷한 사진 묶음은 항목의 키 없이 순서로 두어서, 바뀌면 메모리에 넣은 결과(`hidden`, `similarGroups`, `similarMembers`)로 목록째 다시 쓴다.
    /// 기본값을 두지 않는다. 빈 목록을 넘기면 `saved`를 모를 때 디스크의 얼굴이 모두 지워진다.
    func apply(
        _ patch: LibraryPatch, trashed: [TrashedPhoto], faces: [Face], hidden: [DismissedSuggestion],
        similarGroups: [SimilarGroup], similarMembers: [SimilarMember]
    ) {
        guard !patch.isEmpty else { return }
        let result = saved?.applying(patch)
        let trashed = result?.trashed ?? trashed
        let faces = result?.faces ?? faces
        let hidden = result?.hidden ?? hidden
        let similarGroups = result?.similarGroups ?? similarGroups
        let similarMembers = result?.similarMembers ?? similarMembers
        saved = nil
        do {
            let database = try open()
            guard try database.column("SELECT value FROM meta WHERE key = 'revision'").first != nil else { return }
            let trashedById = Dictionary(trashed.map { ($0.id, $0) }) { first, _ in first }
            let encoder = APIClient.encoder
            try database.transaction {
                for photo in patch.photos where photo.deletedAt == nil {
                    try upsert(.photos, key: photo.id, json: try encoder.encode(photo), atFront: false, in: database)
                    try database.run("DELETE FROM items WHERE list = ? AND key = ?", .text(List.trashed.rawValue), .text(photo.id))
                }
                // 맨 앞에 하나씩 넣으므로 뒤에서부터 넣어야 메모리(`applying`)처럼 답의 순서대로 앞에 선다.
                for photo in patch.photos.reversed() where photo.deletedAt != nil {
                    guard let row = trashedById[photo.id] else { continue }
                    try upsert(.trashed, key: photo.id, json: try encoder.encode(TrashRow(row)), atFront: true, in: database)
                    try database.run("DELETE FROM items WHERE list = ? AND key = ?", .text(List.photos.rawValue), .text(photo.id))
                }
                for id in patch.purgedIds {
                    try database.run("DELETE FROM items WHERE list = ? AND key = ?", .text(List.trashed.rawValue), .text(id))
                }
                for folder in patch.folders {
                    try upsert(.folders, key: folder.id, json: try encoder.encode(folder), atFront: false, in: database)
                }
                for id in patch.removedTagIds {
                    try database.run("DELETE FROM items WHERE list = ? AND key = ?", .text(List.tags.rawValue), .text(id))
                }
                for tag in patch.tags where !patch.removedTagIds.contains(tag.id) {
                    try upsert(.tags, key: tag.id, json: try encoder.encode(tag), atFront: false, in: database)
                }
                try replace(.photoTags, of: patch.photoTagsOf, with: patch.photoTags, key: RowKey.photoTag, in: database)
                try replace(.memos, of: Set(patch.memoOwners.map(\.key)), with: patch.memos, key: RowKey.memo, in: database)
                try replace(.links, of: patch.linksOf, with: patch.links, key: RowKey.link, in: database)
                for face in faces where patch.faceTags[face.id] != nil {
                    try upsert(.faces, key: face.id, json: try encoder.encode(face), atFront: false, in: database)
                }
                if !patch.hidden.isEmpty { try rewrite(.hidden, hidden, in: database) }
                if !patch.similar.isEmpty {
                    try rewrite(.similarGroups, similarGroups, in: database)
                    try rewrite(.similarMembers, similarMembers, in: database)
                }
                for (id, at) in patch.orderedDismissed {
                    let key = RowKey.dismissed(id.kind, id.targetId)
                    try database.run("DELETE FROM items WHERE list = ? AND key = ?", .text(List.dismissed.rawValue), .text(key))
                    guard let at else { continue }
                    let row = DismissedRow(DismissedCleanupItem(id: id, dismissedAt: at))
                    try upsert(.dismissed, key: key, json: try encoder.encode(row), atFront: false, in: database)
                }
            }
            saved = result
        } catch {
            // 못 넣었으면 디스크에는 쓰기 전 값이 남는다. 서버보다 오래된 값이라 다음에 받으면 바뀐다.
        }
    }

    /// 마지막 전체 받기 뒤 이 앱이 쓴 것(`OwnWrites`). 적지 않은 옛 캐시이거나 읽지 못하면 nil이다. 그때는 받아 둔 값이 이 앱의 쓰기로만 달라졌는지 모른다.
    func ownWrites() -> OwnWrites? {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)),
              let row = try? open().column("SELECT value FROM meta WHERE key = 'own_writes'").first else { return nil }
        return try? JSONDecoder().decode(OwnWrites.self, from: row)
    }

    /// 목록이 없는 파일에는 적지 않는다. 적어 두면 다음에 받은 목록이 이 기록과 엇갈린다.
    func saveOwnWrites(_ ownWrites: OwnWrites) {
        guard let database = try? open(), (try? database.column("SELECT value FROM meta WHERE key = 'revision'").first) != nil,
              let json = try? JSONEncoder().encode(ownWrites) else { return }
        try? database.run("INSERT OR REPLACE INTO meta (key, value) VALUES ('own_writes', ?)", .text(String(decoding: json, as: UTF8.self)))
    }

    /// 받은 편지함 폴더의 id. 서버가 따로 알려 주는 값이라 목록과 따로 둔다. 서버가 꺼져도 홈 화면이 받은 편지함을 찾는다.
    func inboxFolderId() -> Folder.ID? {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)),
              let row = try? open().column("SELECT value FROM meta WHERE key = 'inbox_folder_id'").first else { return nil }
        return String(decoding: row, as: UTF8.self)
    }

    func saveInboxFolderId(_ id: Folder.ID) {
        try? open().run("INSERT OR REPLACE INTO meta (key, value) VALUES ('inbox_folder_id', ?)", .text(id))
    }

    /// 디스크에 벡터가 있는 얼굴 id. 벡터는 읽지 않는다. 파일이 없거나 읽지 못하면 비어 있다.
    func faceVectorIds() -> Set<Face.ID> {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)),
              let rows = try? open().column("SELECT id FROM embeddings") else { return [] }
        return Set(rows.map { String(decoding: $0, as: UTF8.self) })
    }

    /// 디스크의 벡터 전부. 얼굴을 견줄 때만 부른다. 6천 개면 12MB쯤이라 켤 때(`load`) 읽지 않는다.
    func faceVectors() -> [Face.ID: [Double]] {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)),
              let rows = try? open().rows("SELECT id, vector FROM embeddings", columns: 2) else { return [:] }
        var vectors: [Face.ID: [Double]] = [:]
        for row in rows { vectors[String(decoding: row[0], as: UTF8.self)] = FaceVectorBlob.vector(row[1]) }
        return vectors
    }

    /// 받은 벡터를 둔다. 디스크의 목록에 있는 얼굴의 것만 둔다. 받는 사이에 목록에서 빠진 얼굴의 벡터를 남기지 않는다.
    /// 이미 있는 벡터는 그대로 둔다(벡터는 바뀌지 않는다). 못 두면 다음에 켤 때 다시 받는다.
    func saveFaceVectors(_ vectors: [Face.ID: [Double]]) {
        let rows: [[SQLiteDatabase.Value]] = vectors.compactMap { id, vector in
            vector.isEmpty ? nil : [.text(id), .blob(FaceVectorBlob.data(vector)), .text(List.faces.rawValue)]
        }
        guard !rows.isEmpty, FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)),
              let database = try? open() else { return }
        try? database.transaction {
            try database.run(
                "INSERT OR IGNORE INTO embeddings (id, vector) SELECT ?1, ?2 WHERE EXISTS (SELECT 1 FROM items WHERE list = ?3 AND key = ?1)",
                rows
            )
        }
    }

    /// 벡터를 모두 지운다. 로그아웃할 때 부른다. 얼굴 정보라 남기지 않는다. 목록은 두어 다시 로그인하면 벡터만 다시 받는다.
    func removeFaceVectors() {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else { return }
        do {
            try open().run("DELETE FROM embeddings")
        } catch {
            // 표를 비우지 못하면 파일째 지운다. 벡터를 남기는 것보다 목록을 다시 받는 편이 낫다.
            removeAll()
        }
    }

    /// 파일을 지운다. 다음에 서버에서 받으면 다시 만든다.
    func removeAll() {
        database = nil
        saved = nil
        isMoveDeferred = false
        fileResets += 1
        for suffix in ["", "-journal", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: directory.appending(path: "library.sqlite\(suffix)"))
        }
    }

    /// `owners`(사진 id나 `day:날짜`)에 딸린 줄을 모두 지우고 `items` 중 그 주인의 것을 맨 뒤에 넣는다.
    /// 줄의 키가 `주인 + RowKey.separator`로 시작해서, 디스크에 무엇이 있는지 읽지 않고 범위로 지운다.
    private func replace<Item: Encodable>(
        _ list: List, of owners: Set<String>, with items: [Item], key: (Item) -> String, in database: SQLiteDatabase
    ) throws {
        guard !owners.isEmpty else { return }
        for owner in owners {
            try database.run(
                "DELETE FROM items WHERE list = ? AND key >= ? AND key < ?",
                .text(list.rawValue), .text(owner + RowKey.separator), .text(owner + RowKey.separatorEnd)
            )
        }
        for item in items {
            let key = key(item)
            guard owners.contains(where: { key.hasPrefix($0 + RowKey.separator) }) else { continue }
            try upsert(list, key: key, json: try APIClient.encoder.encode(item), atFront: false, in: database)
        }
    }

    /// 순번을 키로 쓰는 목록을 통째로 바꾼다(`write`와 같은 모양).
    private func rewrite<Item: Encodable>(_ list: List, _ items: [Item], in database: SQLiteDatabase) throws {
        try database.run("DELETE FROM items WHERE list = ?", .text(list.rawValue))
        let rows: [[SQLiteDatabase.Value]] = try items.enumerated().map { index, item in
            [.text(list.rawValue), .text(String(index)), .integer(index), .blob(try APIClient.encoder.encode(item))]
        }
        try database.run("INSERT OR REPLACE INTO items (list, key, seq, json) VALUES (?, ?, ?, ?)", rows)
    }

    /// 있던 줄은 자리를 지키고 값만 바꾼다. 없던 줄은 맨 뒤나 맨 앞에 넣는다.
    /// 휴지통은 서버가 최근에 버린 것부터 주므로 앞에, 나머지는 서버가 새것을 뒤에 붙이므로 뒤에 넣는다.
    private func upsert(_ list: List, key: String, json: Data, atFront: Bool, in database: SQLiteDatabase) throws {
        let seq = atFront ? "(SELECT COALESCE(MIN(seq), 0) - 1 FROM items WHERE list = ?1)" : "(SELECT COALESCE(MAX(seq), -1) + 1 FROM items WHERE list = ?1)"
        try database.run(
            "INSERT INTO items (list, key, seq, json) VALUES (?1, ?2, \(seq), ?3) ON CONFLICT (list, key) DO UPDATE SET json = excluded.json",
            .text(list.rawValue), .text(key), .blob(json)
        )
    }

    /// 열지 못하거나, 모양이 다르거나, 표를 만들다 꺼진 파일은 지우고 새로 만든다. 서버에서 다시 받으면 된다.
    /// 버전 3, 4를 옮기다 파일 탓이 아닌 오류로 멈췄으면 지우지 않고 `MoveDeferred`를 던진다. 이번 실행은 다시 옮기지 않는다.
    private func open() throws -> SQLiteDatabase {
        if let database { return database }
        if isMoveDeferred { throw MoveDeferred() }
        do {
            database = try openFile()
        } catch is MoveDeferred {
            isMoveDeferred = true
            throw MoveDeferred()
        } catch {
            removeAll()
            database = try openFile()
        }
        return database!
    }

    private func openFile() throws -> SQLiteDatabase {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: fileURL.path(percentEncoded: false))
        switch try version(of: database) {
        case Self.schemaVersion:
            return database
        case 0:
            // 페이지 크기는 표를 만들기 전에만 바꿀 수 있다.
            try database.execute("PRAGMA page_size = \(Self.pageSize)")
            // 표와 버전을 한 트랜잭션으로 만든다. 중간에 꺼지면 빈 파일로 남아 다음에 처음부터 만든다.
            try database.transaction {
                try database.execute("""
                    CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                    CREATE TABLE items (list TEXT NOT NULL, key TEXT NOT NULL, seq INTEGER NOT NULL, json BLOB NOT NULL, PRIMARY KEY (list, key));
                    CREATE INDEX items_order ON items (list, seq);
                    CREATE TABLE embeddings (id TEXT PRIMARY KEY, vector BLOB NOT NULL);
                    PRAGMA user_version = \(Self.schemaVersion);
                    """)
            }
            return database
        case 3:
            // 한 트랜잭션으로 옮긴다. 실패하면 3인 채로 남는다. 줄을 풀지 못했거나 파일이 깨졌으면 부르는 쪽(`open`)이 지워 서버에서 다시 받는다.
            // 디스크가 모자라거나 읽고 쓰지 못한 것이면 멀쩡한 파일이라 두고, 다음에 켤 때 다시 옮긴다. 디스크가 모자랄 때 지우면 서버에 닿지 못하는 동안 빈 화면이다.
            do {
                try database.transaction {
                    try Self.moveVectors(in: database)
                    try Self.forgetSyncPoint(in: database)
                }
            } catch where !Self.isBroken(by: error) {
                throw MoveDeferred()
            }
            // 벡터 줄이 4KB 페이지에 하나씩 들어가 파일이 줄지 않는다. 한 번 다시 짠다. 못 해도 파일은 그대로 쓸 수 있다.
            try? database.execute("PRAGMA page_size = \(Self.pageSize); VACUUM")
            return database
        case 4:
            do {
                try database.transaction { try Self.forgetSyncPoint(in: database) }
            } catch where !Self.isBroken(by: error) {
                throw MoveDeferred()
            }
            return database
        default:
            throw SQLiteDatabase.Failure(code: -1)
        }
    }

    /// 버전 3의 얼굴 줄에서 벡터를 떼어 `embeddings`에 두고, 얼굴 줄은 같은 자리(`seq`)에 얼굴 id를 키로 다시 쓴다.
    /// 목록과 토큰은 그대로라, 업데이트 뒤 처음 켤 때도 바뀐 것만 받는다. 줄 하나라도 읽지 못하면 던진다.
    private static func moveVectors(in database: SQLiteDatabase) throws {
        let rows = try database.rows("SELECT seq, json FROM items WHERE list = ?", .text(List.faces.rawValue), columns: 2)
        var faceRows: [[SQLiteDatabase.Value]] = []
        var vectorRows: [[SQLiteDatabase.Value]] = []
        for row in rows {
            guard let seq = Int(String(decoding: row[0], as: UTF8.self)) else { throw SQLiteDatabase.Failure(code: -1) }
            let face = try APIClient.decoder.decode(Face.self, from: row[1])
            if let vector = face.embedding, !vector.isEmpty { vectorRows.append([.text(face.id), .blob(FaceVectorBlob.data(vector))]) }
            faceRows.append([
                .text(List.faces.rawValue), .text(face.id), .integer(seq), .blob(try APIClient.encoder.encode(face.with(embedding: nil))),
            ])
        }
        try database.execute("CREATE TABLE embeddings (id TEXT PRIMARY KEY, vector BLOB NOT NULL)")
        try database.run("DELETE FROM items WHERE list = ?", .text(List.faces.rawValue))
        // 같은 id의 얼굴이 둘이면 키가 겹쳐 실패한다. 그때는 다시 받는다.
        try database.run("INSERT INTO items (list, key, seq, json) VALUES (?, ?, ?, ?)", faceRows)
        try database.run("INSERT INTO embeddings (id, vector) VALUES (?, ?)", vectorRows)
    }

    /// 버전 4까지의 사진 줄에는 서버가 새로 준 칸(`taken_at_from_exif`)이 없다. 토큰을 지워 다음에 목록 전체를 받게 하고 버전을 올린다.
    /// 줄은 두어서 받기 전에도 화면이 비지 않는다. 받은 뒤에는 달라진 줄만 다시 쓴다(`save`).
    private static func forgetSyncPoint(in database: SQLiteDatabase) throws {
        try writeSyncPoint(nil, in: database)
        try database.execute("PRAGMA user_version = \(schemaVersion)")
    }

    /// 옮기기가 실패한 까닭이 파일에 있는지. 줄을 풀지 못했거나(`moveVectors`가 던진 -1, 풀기 오류), 얼굴 id가 겹쳤거나, 파일이 깨졌으면 그렇다.
    /// 디스크 모자람(`SQLITE_FULL`), 읽기·쓰기 오류(`SQLITE_IOERR`), 잠김, 읽기 전용은 파일 탓이 아니라 다시 하면 된다.
    static func isBroken(by error: any Error) -> Bool {
        guard let failure = error as? SQLiteDatabase.Failure else { return true }
        return failure.code == -1 || [SQLITE_CORRUPT, SQLITE_NOTADB, SQLITE_FORMAT, SQLITE_CONSTRAINT, SQLITE_MISMATCH].contains(failure.code & 0xFF)
    }

    /// 버전 3을 옮기지 못했고 파일은 그대로 둔다(`isMoveDeferred`).
    private struct MoveDeferred: Error {}

    /// SQLite 페이지 크기. 벡터 한 줄이 2KB 남짓이라 기본 4KB 페이지에는 하나씩만 들어가 절반이 빈다. 16KB면 일곱 줄이 들어간다.
    private static let pageSize = 16_384

    private func version(of database: SQLiteDatabase) throws -> Int {
        let row = try database.column("PRAGMA user_version").first ?? Data()
        return Int(String(decoding: row, as: UTF8.self)) ?? 0
    }

    private enum List: String {
        case faces, hidden, dismissed, photoTags = "photo_tags", memos, links
        case similarMembers = "similar_members", similarGroups = "similar_groups", tags, photos, trashed, folders
    }

    private enum RowWrite {
        /// 목록째 지우고 다시 넣는다.
        case list(List, [[SQLiteDatabase.Value]])
        case delete(List, key: String)
        /// 자리(`seq`)는 그대로 두고 값만 바꾼다.
        case update(List, key: String, json: Data)
        case insert(List, key: String, json: Data, atFront: Bool)
    }
}

/// 얼굴 벡터를 디스크에 둘 모양. 32비트 실수를 이어 붙인다. 서버의 값이 소수 넷째 자리라 32비트로 충분하고,
/// 512차원이 2KB라 JSON 글자(3.7KB)의 절반쯤이다. 읽은 값은 끝자리가 1e-8쯤 달라 묶기 기준값(0.55)에 닿지 않는다.
private enum FaceVectorBlob {
    static func data(_ vector: [Double]) -> Data {
        vector.map { Float32($0) }.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func vector(_ data: Data) -> [Double] {
        data.withUnsafeBytes { raw in
            (0..<raw.count / MemoryLayout<Float32>.size).map { Double(raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float32.self)) }
        }
    }
}

/// 디스크의 목록과 짝인 `/sync`의 토큰과, 마지막으로 목록 전체를 받은 때. 하루가 지나면 뒤에서 전체를 받는다.
struct SyncPoint: Equatable, Sendable {
    let token: String
    let fullAt: Date
}

/// 키가 있는 목록의 앞뒤. 있던 줄이 같은 순서로 남고 새 줄이 앞이나 뒤에만 붙었을 때만 만든다. 아니면 nil이라 목록째 다시 쓴다.
private struct KeyedDiff<Item: Equatable> {
    var removed: [String] = []
    var updated: [Item] = []
    var front: [Item] = []
    var back: [Item] = []

    init?(_ items: [Item], was: [Item], key: (Item) -> String) {
        var old: [String: Item] = [:]
        for item in was where old.updateValue(item, forKey: key(item)) != nil { return nil }
        let keys = items.map(key)
        let present = Set(keys)
        guard present.count == keys.count else { return nil }
        let kept = was.map(key).filter(present.contains)
        var index = 0
        while index < items.count, old[keys[index]] == nil {
            front.append(items[index])
            index += 1
        }
        for keptKey in kept {
            guard index < items.count, keys[index] == keptKey else { return nil }
            if items[index] != old[keptKey] { updated.append(items[index]) }
            index += 1
        }
        while index < items.count {
            guard old[keys[index]] == nil else { return nil }
            back.append(items[index])
            index += 1
        }
        removed = was.map(key).filter { !present.contains($0) }
    }
}

extension LibraryCache {
    /// 캐시가 어느 서버의 것인지 적어 둔 파일. 다른 서버의 캐시면 사진 id가 겹쳐도 다른 사진이라 모두 지운다.
    private static let serverFileName = "server"

    /// 업로드 큐를 서버마다 가른 빌드가 표시를 적었다는 파일. `claim`이 표시보다 먼저 쓴다.
    private static let queuesSplitFileName = "server.queues-split"

    /// 서버를 가르기 전의 업로드 큐(`UploadQueue/`)를 마지막으로 쓴 서버 주소. 모르면 nil이다.
    /// 옛 빌드만 표시를 적었을 때 그 주소를 준다. 큐를 가른 빌드가 표시를 고쳐 쓴 뒤라면(`queuesSplitFileName`이 있으면)
    /// 그 주소는 옛 큐의 주인이 아니라 지금 빌드의 서버라 nil이다. 옛 큐를 옮기다 실패했거나 `claim`이 먼저 불린 때다.
    nonisolated static func legacyQueueServer(_ directory: URL) -> String? {
        guard !FileManager.default.fileExists(atPath: directory.appending(path: queuesSplitFileName).path(percentEncoded: false))
        else { return nil }
        return try? String(contentsOf: directory.appending(path: serverFileName), encoding: .utf8)
    }

    /// 이 서버의 캐시로 쓴다. 다른 서버의 캐시였으면 `directory`와 `others`를 지운다. 폴더는 iCloud 백업에서 뺀다.
    /// 앱을 켤 때 한 번 부른다. 지우는 것은 이름만 바꿔 두고 뒤에서 하므로 오래 걸리지 않는다.
    nonisolated static func claim(_ directory: URL, for server: URL, clearing others: [URL] = []) {
        let fileManager = FileManager.default
        let marker = directory.appending(path: serverFileName)
        let name = server.absoluteString
        if let saved = try? String(contentsOf: marker, encoding: .utf8), saved == name { return }
        let leftovers = ([directory] + others).filter { fileManager.fileExists(atPath: $0.path(percentEncoded: false)) }
        let moved = leftovers.compactMap { url -> URL? in
            let aside = url.deletingLastPathComponent().appending(path: ".removing-\(UUID().uuidString)")
            return (try? fileManager.moveItem(at: url, to: aside)) == nil ? nil : aside
        }
        if !moved.isEmpty {
            Task.detached(priority: .utility) { for url in moved { try? FileManager.default.removeItem(at: url) } }
        }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            // 표시보다 먼저 쓴다. 표시가 바뀌었으면 이 파일도 있어서, 옛 큐의 주인으로 지금 서버를 읽지 않는다.
            try Data().write(to: directory.appending(path: queuesSplitFileName), options: .atomic)
            try Data(name.utf8).write(to: marker, options: .atomic)
        } catch {
            // 표시를 못 남기면 다음에 켤 때 다시 지우고 받는다. 남의 캐시를 쓰는 것보다 낫다.
        }
    }
}

/// 순번이 아니라 항목으로 정한 줄의 키. 쓰기의 답으로 그 줄만 지우고 넣는다.
/// 사진이나 하루에 딸린 것은 주인을 앞에 두어 주인 하나의 줄을 범위로 지운다(`LibraryCache.replace`).
private enum RowKey {
    /// id에 들어가지 않는 글자. 범위의 끝은 그다음 글자다.
    static let separator = "\u{1F}"
    static let separatorEnd = "\u{20}"

    static func photoTag(_ row: PhotoTag) -> String { row.photoId + separator + row.tagId }
    static func memo(_ memo: Memo) -> String { memo.owner.key + separator + memo.id }
    static func link(_ link: PhotoLink) -> String { link.photoId + separator + link.id }
    static func dismissed(_ kind: CleanupKind, _ targetId: String) -> String { kind.rawValue + separator + targetId }
}

/// `TrashedPhoto`를 디스크에 둘 모양. 사진 값에 비우기 상태를 붙인다.
private struct TrashRow: Codable, Equatable {
    let photo: Photo
    let deletedAt: Date
    let purgeRequestedAt: Date?
    /// 이 칸이 생기기 전에 받아 둔 줄에는 없어서 nil로 읽힌다. 다음에 휴지통을 받으면 채워진다.
    let purgeAfter: Date?
    let isPurging: Bool
    let purgeError: String?

    init(_ item: TrashedPhoto) {
        photo = item.photo
        deletedAt = item.deletedAt
        purgeRequestedAt = item.purgeRequestedAt
        purgeAfter = item.purgeAfter
        isPurging = item.isPurging
        purgeError = item.purgeError?.rawValue
    }

    var item: TrashedPhoto {
        TrashedPhoto(
            photo: photo, deletedAt: deletedAt, purgeRequestedAt: purgeRequestedAt, purgeAfter: purgeAfter, isPurging: isPurging,
            purgeError: purgeError.flatMap(PurgeResult.Reason.init)
        )
    }
}

/// `DismissedCleanupItem`을 디스크에 둘 모양.
private struct DismissedRow: Codable, Equatable {
    let kind: CleanupKind
    let targetId: String
    let dismissedAt: Date

    init(_ item: DismissedCleanupItem) {
        kind = item.id.kind
        targetId = item.id.targetId
        dismissedAt = item.dismissedAt
    }

    var item: DismissedCleanupItem { DismissedCleanupItem(id: .init(kind: kind, targetId: targetId), dismissedAt: dismissedAt) }
}
