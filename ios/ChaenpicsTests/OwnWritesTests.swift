import Foundation
import Testing
@testable import Chaenpics

/// 서버에 닿지 못해 받아 둔 목록을 보이다 다시 닿았을 때, 이 앱의 쓰기만으로는 "새로 불러오기"를 띄우지 않는다(docs/CACHING.md 9).
/// 쓰기 뒤에 목록을 다시 받지 않아 받아 둔 `revision`이 늘 뒤처지기 때문이다. 다른 기기의 변경이 끼었거나 모르면 지금처럼 막는다.
@Suite(.timeLimit(.minutes(1)))
struct OwnWritesTests {
    private static func cache() -> LibraryCache {
        LibraryCache(directory: URL.temporaryDirectory.appending(path: "OwnWritesTests-\(UUID().uuidString)", directoryHint: .isDirectory))
    }

    private static func edit(_ id: Photo.ID, favorite: Bool = true) -> [Photo.ID: PhotoEdits] { [id: PhotoEdits(favorite: favorite)] }

    /// 이 앱이 한 장을 바꾼 뒤 앱을 닫고, 서버에 닿지 못할 때 다시 켜서 디스크의 목록을 보인 뒤, 서버가 돌아온다.
    /// `between`은 앱을 닫은 동안 다른 기기가 하는 일이다.
    private static func reconnectAfterRestart(
        prepare: (HTTPPhotoRepository, String) async throws -> Void = { _, _ in },
        between: (String) async throws -> Void = { _ in }
    ) async throws -> (repository: HTTPPhotoRepository, server: WriteServer) {
        let server = try WriteServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap(server.handle))
        let cache = Self.cache()
        let first = makeRepository(host: host, cache: cache)
        _ = try await first.allPhotos()
        _ = try await first.editPhotos(edit("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        try await prepare(first, cache.directory.path(percentEncoded: false))
        try await between(host)

        power.isDown = true
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        #expect(try await restarted.allPhotos().first { $0.id == "photo-02" }?.favorite == true)
        // 켜자마자 디스크의 값을 보이고 뒤에서 맞추는 받기가 닿지 못하고 끝난 뒤에 서버가 돌아온다.
        await restarted.library.untilSavedSynced()
        power.isDown = false
        _ = try await restarted.allPhotos()
        return (restarted, server)
    }

    @Test("쓰고 앱을 닫은 뒤 오프라인으로 켜고 다시 닿으면, 다시 읽으라고 하지 않고 쓰기를 막지 않아야 한다")
    func ownWriteThenOfflineRestart() async throws {
        let (repository, server) = try await Self.reconnectAfterRestart()

        #expect(await repository.state().mustReread == false)
        _ = try await repository.editPhotos(Self.edit("photo-03"), confirmedCount: nil, changeId: PhotoChange.newId())
        #expect(server.photos.first { $0.id == "photo-03" }?.favorite == true)
    }

    @Test("켜 둔 채 쓴 뒤 잠깐 끊겨 받아 둔 값을 보였다가 다시 닿아도, 다시 읽으라고 하지 않아야 한다")
    func ownWriteThenShortDisconnect() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap(server.handle))
        let repository = makeRepository(host: host, cache: Self.cache())
        _ = try await repository.allPhotos()
        _ = try await repository.editPhotos(Self.edit("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())

        power.isDown = true
        await #expect(throws: APIError.self) { try await repository.syncLibrary() }
        #expect(try await repository.allPhotos().first { $0.id == "photo-02" }?.favorite == true)
        power.isDown = false
        _ = try await repository.allPhotos()

        #expect(await repository.state().mustReread == false)
        _ = try await repository.editPhotos(Self.edit("photo-03"), confirmedCount: nil, changeId: PhotoChange.newId())
    }

    @Test("그사이 다른 기기가 다른 사진을 바꿨으면 다시 읽을 때까지 쓰기를 막아야 한다")
    func otherDeviceChangedAnotherPhoto() async throws {
        let (repository, server) = try await Self.reconnectAfterRestart(between: { host in
            _ = try await makeRepository(host: host).editPhotos(Self.edit("photo-03"), confirmedCount: nil, changeId: PhotoChange.newId())
        })
        let writes = server.writeLog.count

        #expect(await repository.state().mustReread)
        await #expect(throws: LibraryOutdated()) {
            try await repository.editPhotos(Self.edit("photo-04"), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        #expect(server.writeLog.count == writes)
    }

    @Test("이 앱이 바꾼 사진을 그 뒤 다른 기기도 바꿨으면 막아야 한다")
    func otherDeviceChangedTheSamePhoto() async throws {
        let (repository, _) = try await Self.reconnectAfterRestart(between: { host in
            _ = try await makeRepository(host: host)
                .editPhotos(Self.edit("photo-02", favorite: false), confirmedCount: nil, changeId: PhotoChange.newId())
        })

        #expect(await repository.state().mustReread)
    }

    @Test("이 앱의 기록이 없는 옛 캐시나 읽지 못하는 기록이면 막아야 한다", arguments: [nil, "not json"])
    func missingOrBrokenRecordBlocks(record: String?) async throws {
        let (repository, _) = try await Self.reconnectAfterRestart(prepare: { _, directory in
            let database = try SQLiteDatabase(path: directory + "/library.sqlite")
            if let record {
                try database.run("UPDATE meta SET value = ? WHERE key = 'own_writes'", .text(record))
            } else {
                try database.run("DELETE FROM meta WHERE key = 'own_writes'")
            }
        })

        #expect(await repository.state().mustReread)
    }

    @Test("답을 못 받은 쓰기가 있었으면 그 뒤 오프라인으로 켜고 다시 닿을 때 막아야 한다")
    func lostReplyBlocks() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap(server.handle))
        let cache = Self.cache()
        let first = makeRepository(host: host, cache: cache)
        _ = try await first.allPhotos()
        server.setMode { _, _ in .saveThenDrop }
        await #expect(throws: APIError.self) {
            try await first.editPhotos(Self.edit("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        server.setMode { _, _ in .normal }

        power.isDown = true
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        _ = try await restarted.allPhotos()
        await restarted.library.untilSavedSynced()
        power.isDown = false
        _ = try await restarted.allPhotos()

        #expect(await restarted.state().mustReread)
    }

    @Test("전체 받기가 끝나면 기록을 비워야 한다. 쌓인 얼굴 id와 모르는 쓰기가 다음 견주기에 남지 않는다")
    func fullFetchClearsTheRecord() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let cache = Self.cache()
        let repository = makeRepository(host: host, cache: cache)
        _ = try await repository.allPhotos()
        await repository.library.recordUploads(faces: ["face-1"], similarPhotos: ["photo-02"])
        await repository.library.needsFetch()
        #expect(await LibraryCache(directory: cache.directory).ownWrites()
            == OwnWrites(isUncertain: true, faceIds: ["face-1"], similarPhotoIds: ["photo-02"]))

        _ = try await repository.allPhotos()

        #expect(await LibraryCache(directory: cache.directory).ownWrites() == OwnWrites())
    }

    @Test("옮기면 들고 나간 두 폴더의 updatedAt을 다시 받지 않고 올려야 한다")
    func movingTouchesBothFolders() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let moved = try #require(try await repository.allPhotos().first)
        let folders = try await repository.folders()
        let target = try #require(folders.first { $0.id != moved.folderId })
        let started = Date.now

        _ = try await repository.editPhotos([moved.id: PhotoEdits(folderId: target.id)], confirmedCount: nil, changeId: PhotoChange.newId())
        let after = Dictionary(uniqueKeysWithValues: try await repository.folders().map { ($0.id, $0.updatedAt) })

        for id in [moved.folderId, target.id] { #expect(try #require(after[id]) >= started) }
        for folder in folders where ![moved.folderId, target.id].contains(folder.id) { #expect(after[folder.id] == folder.updatedAt) }
        #expect(FakeServer.requests(host).filter { $0.path == "/faces" && $0.url!.query() == nil }.count == 1)
    }

    @Test("휴지통에 넣으면 나간 폴더만, 복구하면 들어온 폴더만, 다른 값만 바뀌면 어느 폴더도 올리지 않아야 한다")
    func touchedFoldersFollowTheServer() throws {
        let seed = try SeedServer().library
        let library = HTTPLibrary(
            faces: [], hidden: [], dismissed: [], photoTags: [], memos: [], links: [], similarMembers: [], similarGroups: [],
            tags: [], photos: seed.photos, trashed: [], folders: seed.folders, revision: "r1"
        )
        let photo = try #require(library.photos.first)
        let now = Date.now.addingTimeInterval(60)
        func touched(_ changed: Photo, in library: HTTPLibrary) -> Set<Folder.ID> {
            Set(LibraryPatch(photos: [changed]).touchingFolders(in: library, at: now).folders.filter { $0.updatedAt == now }.map(\.id))
        }

        var thrown = photo
        thrown.deletedAt = .now
        #expect(touched(thrown, in: library) == [photo.folderId])

        var inTrash = library
        inTrash.photos.removeAll { $0.id == photo.id }
        inTrash.trashed.append(TrashedPhoto(photo: thrown, deletedAt: .now))
        #expect(touched(photo, in: inTrash) == [photo.folderId])

        var starred = photo
        starred.favorite.toggle()
        #expect(touched(starred, in: library).isEmpty)
    }
}
