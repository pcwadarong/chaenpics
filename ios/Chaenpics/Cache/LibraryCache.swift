import Foundation

/// 서버에서 끝까지 받은 목록(`HTTPLibrary`)을 폰에 남긴다. 서버에 닿지 못할 때 이 값으로 폴더와 사진을 보여준다.
///
/// SQLite 파일 하나에 한 줄에 항목 하나씩 둔다.
/// - 12개 목록을 한 트랜잭션으로 바꾼다. 같은 `revision`으로 끝까지 받은 것만 들어오고, 쓰다 꺼져도 앞의 캐시가 그대로다.
/// - 이 앱이 쓴 뒤에는 바뀐 사진의 줄만 고친다. 2만 장이면 목록 전체가 18MB쯤이라 별 하나에 다시 쓰지 않는다.
///
/// 디스크 오류는 화면에 알리지 않는다. 캐시는 서버의 사본이라, 못 쓰면 다음에 서버에서 다시 받는다.
actor LibraryCache {
    /// 줄의 모양이 바뀌면 올린다. 다른 값이 적힌 파일은 지우고 서버에서 다시 받는다.
    static let schemaVersion = 1

    nonisolated let directory: URL
    private var database: SQLiteDatabase?
    /// 마지막으로 디스크에 둔 목록. 같으면 다시 쓰지 않는다. 사진 한 장만 고친 뒤에는 디스크와 달라 nil이다.
    private var saved: HTTPLibrary?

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
        } catch {
            removeAll()
            return nil
        }
    }

    /// 목록 전체를 바꾼다. 실패하면 앞의 캐시가 그대로 남는다. 디스크에 둔 것과 같아 쓰지 않았거나 실패하면 false다.
    @discardableResult
    func save(_ library: HTTPLibrary) -> Bool {
        guard library != saved else { return false }
        do {
            let database = try open()
            let encoder = APIClient.encoder
            func rows<Item: Encodable>(_ name: List, _ items: [Item], key: (Item) -> String?) throws -> [[SQLiteDatabase.Value]] {
                try items.enumerated().map { index, item in
                    [.text(name.rawValue), .text(key(item) ?? String(index)), .integer(index), .blob(try encoder.encode(item))]
                }
            }
            let all = try rows(.faces, library.faces) { _ in nil }
                + rows(.hidden, library.hidden) { _ in nil }
                + rows(.dismissed, library.dismissed.map(DismissedRow.init)) { _ in nil }
                + rows(.photoTags, library.photoTags) { _ in nil }
                + rows(.memos, library.memos) { _ in nil }
                + rows(.links, library.links) { _ in nil }
                + rows(.similarMembers, library.similarMembers) { _ in nil }
                + rows(.similarGroups, library.similarGroups) { _ in nil }
                + rows(.tags, library.tags) { _ in nil }
                + rows(.photos, library.photos) { $0.id }
                + rows(.trashed, library.trashed.map(TrashRow.init)) { $0.photo.id }
                + rows(.folders, library.folders) { $0.id }
            try database.transaction {
                try database.execute("DELETE FROM items")
                try database.run("INSERT OR REPLACE INTO items (list, key, seq, json) VALUES (?, ?, ?, ?)", all)
                try database.run("INSERT OR REPLACE INTO meta (key, value) VALUES ('revision', ?)", .text(library.revision))
            }
            saved = library
            return true
        } catch {
            saved = nil
            return false
        }
    }

    /// 이 앱이 쓴 뒤 서버가 답으로 준 값을 넣는다. 메모리의 `HTTPLibrary.applying(_:)`과 같은 자리에 둔다.
    /// `revision`은 그대로 둔다. 서버의 새 `revision`은 쓰기의 답에 없어서, 다음에 받기 전까지는 디스크가 서버와 같은지 모른다.
    func apply(_ patch: LibraryPatch, trashed: [TrashedPhoto]) {
        guard !patch.isEmpty else { return }
        saved = nil
        do {
            let database = try open()
            guard try database.column("SELECT value FROM meta WHERE key = 'revision'").first != nil else { return }
            let trashedById = Dictionary(trashed.map { ($0.id, $0) }) { first, _ in first }
            let encoder = APIClient.encoder
            try database.transaction {
                for photo in patch.photos {
                    if photo.deletedAt == nil {
                        try upsert(.photos, key: photo.id, json: try encoder.encode(photo), atFront: false, in: database)
                        try database.run("DELETE FROM items WHERE list = ? AND key = ?", .text(List.trashed.rawValue), .text(photo.id))
                    } else if let row = trashedById[photo.id] {
                        try upsert(.trashed, key: photo.id, json: try encoder.encode(TrashRow(row)), atFront: true, in: database)
                        try database.run("DELETE FROM items WHERE list = ? AND key = ?", .text(List.photos.rawValue), .text(photo.id))
                    }
                }
                for id in patch.purgedIds {
                    try database.run("DELETE FROM items WHERE list = ? AND key = ?", .text(List.trashed.rawValue), .text(id))
                }
                for folder in patch.folders {
                    try upsert(.folders, key: folder.id, json: try encoder.encode(folder), atFront: false, in: database)
                }
            }
        } catch {
            // 못 넣었으면 디스크에는 쓰기 전 값이 남는다. 서버보다 오래된 값이라 다음에 받으면 바뀐다.
        }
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

    /// 파일을 지운다. 다음에 서버에서 받으면 다시 만든다.
    func removeAll() {
        database = nil
        saved = nil
        for suffix in ["", "-journal", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: directory.appending(path: "library.sqlite\(suffix)"))
        }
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

    private func open() throws -> SQLiteDatabase {
        if let database { return database }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var database = try SQLiteDatabase(path: fileURL.path(percentEncoded: false))
        if try version(of: database) != Self.schemaVersion {
            // 모양이 다른 파일은 고쳐 쓰지 않고 지운다. 서버에서 다시 받으면 된다.
            if try version(of: database) != 0 {
                removeAll()
                database = try SQLiteDatabase(path: fileURL.path(percentEncoded: false))
            }
            try database.execute("""
                CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE items (list TEXT NOT NULL, key TEXT NOT NULL, seq INTEGER NOT NULL, json BLOB NOT NULL, PRIMARY KEY (list, key));
                CREATE INDEX items_order ON items (list, seq);
                PRAGMA user_version = \(Self.schemaVersion);
                """)
        }
        self.database = database
        return database
    }

    private func version(of database: SQLiteDatabase) throws -> Int {
        let row = try database.column("PRAGMA user_version").first ?? Data()
        return Int(String(decoding: row, as: UTF8.self)) ?? 0
    }

    private enum List: String {
        case faces, hidden, dismissed, photoTags = "photo_tags", memos, links
        case similarMembers = "similar_members", similarGroups = "similar_groups", tags, photos, trashed, folders
    }
}

extension LibraryCache {
    /// 캐시가 어느 서버의 것인지 적어 둔 파일. 다른 서버의 캐시면 사진 id가 겹쳐도 다른 사진이라 모두 지운다.
    private static let serverFileName = "server"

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
            try Data(name.utf8).write(to: marker, options: .atomic)
        } catch {
            // 표시를 못 남기면 다음에 켤 때 다시 지우고 받는다. 남의 캐시를 쓰는 것보다 낫다.
        }
    }
}

/// `TrashedPhoto`를 디스크에 둘 모양. 사진 값에 비우기 상태를 붙인다.
private struct TrashRow: Codable {
    let photo: Photo
    let deletedAt: Date
    let purgeRequestedAt: Date?
    let isPurging: Bool
    let purgeError: String?

    init(_ item: TrashedPhoto) {
        photo = item.photo
        deletedAt = item.deletedAt
        purgeRequestedAt = item.purgeRequestedAt
        isPurging = item.isPurging
        purgeError = item.purgeError?.rawValue
    }

    var item: TrashedPhoto {
        TrashedPhoto(
            photo: photo, deletedAt: deletedAt, purgeRequestedAt: purgeRequestedAt, isPurging: isPurging,
            purgeError: purgeError.flatMap(PurgeResult.Reason.init)
        )
    }
}

/// `DismissedCleanupItem`을 디스크에 둘 모양.
private struct DismissedRow: Codable {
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
