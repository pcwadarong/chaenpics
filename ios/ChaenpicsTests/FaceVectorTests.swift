import Foundation
import SQLite3
import Testing
@testable import Chaenpics

/// 얼굴 벡터를 목록에서 떼어 한 번만 받고 디스크의 다른 표에 두기(docs/CACHING.md 5-2 "얼굴 벡터", 9절 "PR 5의 앱에서 정한 것").

private func emptyCache() -> LibraryCache {
    LibraryCache(directory: URL.temporaryDirectory.appending(path: "FaceVectorTests-\(UUID().uuidString)", directoryHint: .isDirectory))
}

private func vectorRequests(_ host: String) -> [URLRequest] {
    FakeServer.requests(host).filter { $0.path == "/faces/embeddings" }
}

private func fullFetches(_ host: String) -> Int {
    FakeServer.requests(host).filter(\.isFirstFacesPage).count
}

/// 벡터를 따로 주는 새 서버. `/sync`도 있다.
private func newServer() throws -> WriteServer {
    let server = try WriteServer()
    server.serveSync()
    server.serveVectorsApart()
    return server
}

private func library(_ host: String, _ cache: LibraryCache) -> HTTPLibrarySync {
    HTTPLibrarySync(client: makeClient(host: host), cache: LibraryCache(directory: cache.directory), outsideWrites: { 0 })
}

private func vectorsBySeed() throws -> [Face.ID: [Double]] {
    Dictionary(try MockLibrary.load().faces.compactMap { face in face.embedding.flatMap { $0.isEmpty ? nil : (face.id, $0) } }) { first, _ in first }
}

/// 디스크를 거친 벡터. 32비트로 두어 끝자리가 1e-8쯤 달라진다(`FaceVectorBlob`).
private func onDisk(_ vectors: [Face.ID: [Double]]) -> [Face.ID: [Double]] {
    vectors.mapValues { $0.map { Double(Float32($0)) } }
}

/// 버전 4로 둔 파일을 버전 3의 모양으로 되돌린다. 얼굴 줄에 벡터를 다시 넣고 키를 순번으로 둔다. 목록의 다른 줄과 토큰은 그대로다.
private func downgradeToVersion3(_ directory: URL, vectors: [Face.ID: [Double]], breaking brokenFace: Face.ID? = nil) throws {
    let database = try SQLiteDatabase(path: directory.appending(path: "library.sqlite").path())
    let rows = try database.rows("SELECT seq, json FROM items WHERE list = 'faces' ORDER BY seq", columns: 2)
    var faceRows: [[SQLiteDatabase.Value]] = []
    for (index, row) in rows.enumerated() {
        let face = try APIClient.decoder.decode(Face.self, from: row[1])
        var json = try #require(try JSONSerialization.jsonObject(with: APIClient.encoder.encode(face)) as? [String: Any])
        json["has_embedding"] = nil
        json["embedding"] = vectors[face.id] ?? []
        let data = face.id == brokenFace ? Data("{\"id\":".utf8) : try JSONSerialization.data(withJSONObject: json)
        faceRows.append([.text("faces"), .text(String(index)), .integer(index), .blob(data)])
    }
    try database.transaction {
        try database.execute("DROP TABLE embeddings")
        try database.run("DELETE FROM items WHERE list = 'faces'")
        try database.run("INSERT INTO items (list, key, seq, json) VALUES (?, ?, ?, ?)", faceRows)
        try database.execute("PRAGMA user_version = 3")
    }
}

@Suite(.timeLimit(.minutes(2)))
struct FaceVectorTests {
    @Test("새 서버면 목록은 벡터 없이 받고, 벡터는 한 번만 따로 받아 다음에 켤 때 다시 받지 않아야 한다")
    func vectorsComeOnceApart() async throws {
        let server = try newServer()
        let host = FakeServer.start(server.handle)
        let cache = emptyCache()
        let first = library(host, cache)
        let fetched = try await first.refresh()
        await first.untilVectorsFilled()

        let facesRequest = try #require(FakeServer.requests(host).first { $0.isFirstFacesPage })
        #expect(facesRequest.asksFacesWithoutVectors)
        #expect(fetched.faces.allSatisfy { $0.embedding == nil })
        #expect(vectorRequests(host).count == 1)
        let compared = try await first.comparableFaces()
        let want = try vectorsBySeed()
        #expect(Dictionary(compared.compactMap { face in face.embedding.map { (face.id, $0) } }) { a, _ in a } == want)

        // 다시 켜면 바뀐 것만 받고 벡터는 디스크에서 읽는다.
        let restarted = library(host, cache)
        _ = try await restarted.current()
        await restarted.untilSavedSynced()
        await restarted.untilVectorsFilled()
        #expect(vectorRequests(host).count == 1)
        #expect(fullFetches(host) == 1)
        let again = try await restarted.comparableFaces()
        #expect(Dictionary(again.compactMap { face in face.embedding.map { (face.id, $0) } }) { a, _ in a } == onDisk(want))
    }

    @Test("켤 때 디스크의 목록은 벡터 없이 읽고, 벡터는 견줄 때 따로 읽어야 한다")
    func loadSkipsVectors() async throws {
        let mock = try MockLibrary.load()
        let faces = mock.faces.map { $0.with(embedding: nil) }
        let library = HTTPLibrary(
            faces: faces, hidden: [], dismissed: [], photoTags: [], memos: [], links: [], similarMembers: [], similarGroups: [],
            tags: mock.tags, photos: mock.photos, trashed: [], folders: mock.folders, revision: "r1"
        )
        let cache = emptyCache()
        #expect(await cache.save(library))
        await cache.saveFaceVectors(try vectorsBySeed())

        let reopened = LibraryCache(directory: cache.directory)
        let loaded = try #require(await reopened.load())
        #expect(loaded == library)
        #expect(loaded.faces.contains { $0.hasEmbedding })
        #expect(await reopened.faceVectors() == onDisk(try vectorsBySeed()))
        #expect(await reopened.faceVectorIds() == Set(try vectorsBySeed().keys))
    }

    @Test("얼굴 하나의 이름이 바뀌어도 벡터는 다시 쓰지 않고, 목록에서 빠진 얼굴의 벡터는 지워야 한다")
    func vectorsStayUntilTheirFaceGoes() async throws {
        let mock = try MockLibrary.load()
        var library = HTTPLibrary(
            faces: mock.faces.map { $0.with(embedding: nil) }, hidden: [], dismissed: [], photoTags: [], memos: [], links: [],
            similarMembers: [], similarGroups: [], tags: mock.tags, photos: mock.photos, trashed: [], folders: mock.folders, revision: "r1"
        )
        let cache = emptyCache()
        #expect(await cache.save(library))
        await cache.saveFaceVectors(try vectorsBySeed())
        let database = try SQLiteDatabase(path: cache.directory.appending(path: "library.sqlite").path())
        let vectorRows = { try database.rows("SELECT rowid, id FROM embeddings ORDER BY id", columns: 2) }
        let before = try vectorRows()

        let renamed = try #require(library.faces.firstIndex { $0.tagId == nil })
        library.faces[renamed].tagId = "tag-mom"
        #expect(await cache.save(library))
        #expect(try vectorRows() == before)

        let gone = try #require(library.faces.first { $0.hasEmbedding })
        library.faces.removeAll { $0.id == gone.id }
        #expect(await cache.save(library))
        #expect(await cache.faceVectors()[gone.id] == nil)
        #expect(await cache.faceVectors().count == before.count - 1)
        // 목록에 없는 얼굴의 벡터는 두지 않는다. 받는 사이 지운 얼굴의 것이 남지 않는다.
        await cache.saveFaceVectors([gone.id: [1, 0, 0]])
        #expect(await cache.faceVectors()[gone.id] == nil)
    }

    @Test("버전 3 캐시는 벡터까지 옮겨 써서, 업데이트 뒤 처음 켤 때 목록 전체는 한 번 다시 받고 벡터는 다시 받지 않아야 한다")
    func version3CacheMovesVectors() async throws {
        let server = try newServer()
        let host = FakeServer.start(server.handle)
        let cache = emptyCache()
        let first = library(host, cache)
        let fetched = try await first.refresh()
        await first.untilVectorsFilled()
        try downgradeToVersion3(cache.directory, vectors: try vectorsBySeed())

        let updated = library(host, cache)
        #expect(try await updated.current().faces == fetched.faces)
        await updated.untilSavedSynced()
        await updated.untilVectorsFilled()
        // 버전 5에서 사진 줄에 칸이 늘어 목록은 한 번 다시 받는다(`LibraryCache.schemaVersion`).
        #expect(fullFetches(host) == 2)
        #expect(vectorRequests(host).count == 1)
        let compared = try await updated.comparableFaces()
        #expect(Dictionary(compared.compactMap { face in face.embedding.map { (face.id, $0) } }) { a, _ in a } == onDisk(try vectorsBySeed()))
        let database = try SQLiteDatabase(path: cache.directory.appending(path: "library.sqlite").path())
        #expect(try database.column("PRAGMA user_version").first.map { String(decoding: $0, as: UTF8.self) } == "5")
    }

    @Test("버전 3 캐시를 옮기지 못하면 목록 전체를 다시 받고, 캐시 폴더의 다른 파일과 보내지 못한 변경은 그대로 둬야 한다")
    func brokenVersion3CacheIsFetchedAgain() async throws {
        let server = try newServer()
        let host = FakeServer.start(server.handle)
        let cache = emptyCache()
        let first = library(host, cache)
        _ = try await first.refresh()
        await first.untilVectorsFilled()
        let broken = try #require(try MockLibrary.load().faces.first?.id)
        try downgradeToVersion3(cache.directory, vectors: try vectorsBySeed(), breaking: broken)
        // 캐시 폴더 안의 다른 파일(분석 장부)과 다른 폴더의 보내지 못한 변경.
        let ledger = cache.directory.appending(path: "Analysis/ledger.json")
        try FileManager.default.createDirectory(at: ledger.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: ledger)
        let pending = pendingStore(host: host).directory.appending(path: "change.json")
        try FileManager.default.createDirectory(at: pending.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: pending)

        let updated = library(host, cache)
        _ = try await updated.refresh()
        await updated.untilVectorsFilled()
        #expect(fullFetches(host) == 2)
        #expect(vectorRequests(host).count == 2)
        #expect(FileManager.default.fileExists(atPath: ledger.path()))
        #expect(FileManager.default.fileExists(atPath: pending.path()))
    }

    @Test("버전 3을 옮기다 파일 탓이 아닌 오류로 멈추면 파일을 지우지 않고 그 실행은 쓰지 않으며, 다음에 켤 때 옮겨야 한다")
    func version3CacheThatCannotMoveYetStays() async throws {
        let server = try newServer()
        let host = FakeServer.start(server.handle)
        let cache = emptyCache()
        let first = library(host, cache)
        let fetched = try await first.refresh()
        await first.untilVectorsFilled()
        try downgradeToVersion3(cache.directory, vectors: try vectorsBySeed())
        let file = cache.directory.appending(path: "library.sqlite")
        // `LibraryCache`로 읽으면 그때 옮긴다. 옮기기 전의 토큰은 파일에서 바로 읽는다.
        let token = try SQLiteDatabase(path: file.path()).column("SELECT value FROM meta WHERE key = 'sync_token'").first
        #expect(token != nil)
        // 읽기 전용이면 옮기는 트랜잭션이 쓰지 못해 되돌아간다. 디스크가 모자란 때(`SQLITE_FULL`)와 같은 갈래다.
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path())
        let version = {
            try SQLiteDatabase(path: file.path()).column("PRAGMA user_version").first.map { String(decoding: $0, as: UTF8.self) }
        }

        let stuck = LibraryCache(directory: cache.directory)
        #expect(await stuck.load() == nil)
        #expect(await !stuck.save(fetched, syncPoint: SyncPoint(token: "new", fullAt: .now)))
        await stuck.saveInboxFolderId("folder-new")
        #expect(await stuck.faceVectorIds().isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path()))
        #expect(try version() == "3")

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path())
        // 같은 실행에서는 다시 옮기지 않는다.
        #expect(await stuck.load() == nil)
        #expect(try version() == "3")
        let next = LibraryCache(directory: cache.directory)
        #expect(try #require(await next.load()).faces == fetched.faces)
        // 옮기면서 토큰을 지워 다음에 목록 전체를 받는다.
        #expect(await next.syncPoint() == nil)
        #expect(await next.inboxFolderId() != "folder-new")
        #expect(await next.faceVectors() == onDisk(try vectorsBySeed()))
        #expect(try version() == "5")
    }

    @Test("버전 4 캐시일 때, 줄과 벡터는 두고 목록 전체를 한 번 다시 받아 사진의 새 칸을 채우고 벡터는 다시 받지 않아야 한다")
    func version4CacheFetchesListOnce() async throws {
        let server = try newServer()
        let host = FakeServer.start(server.handle)
        let cache = emptyCache()
        let first = library(host, cache)
        let fetched = try await first.refresh()
        await first.untilVectorsFilled()
        let file = cache.directory.appending(path: "library.sqlite")
        try SQLiteDatabase(path: file.path()).execute("PRAGMA user_version = 4")

        let opened = LibraryCache(directory: cache.directory)
        // 받기 전에도 화면이 비지 않게 줄은 그대로 읽힌다.
        #expect(try #require(await opened.load()).photos == fetched.photos)
        #expect(await opened.syncPoint() == nil)
        #expect(await opened.faceVectors() == onDisk(try vectorsBySeed()))

        let updated = library(host, cache)
        _ = try await updated.refresh()
        await updated.untilSavedSynced()
        await updated.untilVectorsFilled()
        #expect(fullFetches(host) == 2)
        #expect(vectorRequests(host).count == 1)
        #expect(try SQLiteDatabase(path: file.path()).column("PRAGMA user_version").first.map { String(decoding: $0, as: UTF8.self) } == "5")
    }

    @Test("옛 서버가 주지 않은 찍은 때의 출처일 때, 버전 4 캐시를 연 뒤 목록 전체를 다시 받으며 채워야 한다")
    func version4CacheFillsMissingExifFlag() async throws {
        let server = try newServer()
        let host = FakeServer.start(server.handle)
        let cache = emptyCache()
        let first = library(host, cache)
        let fetched = try await first.refresh()
        await first.untilVectorsFilled()
        let target = try #require(fetched.photos.first)
        #expect(target.takenAtFromExif == nil, "옛 서버는 값을 주지 않는다")
        try SQLiteDatabase(path: cache.directory.appending(path: "library.sqlite").path()).execute("PRAGMA user_version = 4")

        // 서버가 새 값을 알게 됐다.
        server.changeElsewhere { seed in
            for i in seed.library.photos.indices where seed.library.photos[i].id == target.id {
                seed.library.photos[i].takenAtFromExif = true
            }
        }
        let updated = library(host, cache)
        let refetched = try await updated.refresh()
        await updated.untilSavedSynced()
        await updated.untilVectorsFilled()
        #expect(fullFetches(host) == 2)
        #expect(refetched.photos.first { $0.id == target.id }?.takenAtFromExif == true)
        let saved = try #require(await LibraryCache(directory: cache.directory).load())
        #expect(saved.photos.first { $0.id == target.id }?.takenAtFromExif == true)
    }

    @Test("옮기기 오류는 줄을 풀지 못했거나 파일이 깨졌을 때만 파일 탓으로 보고, 디스크 모자람과 읽기·쓰기 오류는 다시 해야 한다")
    func moveFailureCauses() {
        for code in [SQLITE_FULL, SQLITE_IOERR, SQLITE_IOERR | (3 << 8), SQLITE_READONLY, SQLITE_BUSY, SQLITE_NOMEM] {
            #expect(!LibraryCache.isBroken(by: SQLiteDatabase.Failure(code: code)), "\(code)")
        }
        for code in [-1, SQLITE_CORRUPT, SQLITE_NOTADB, SQLITE_CONSTRAINT, SQLITE_CONSTRAINT | (6 << 8)] {
            #expect(LibraryCache.isBroken(by: SQLiteDatabase.Failure(code: code)), "\(code)")
        }
        #expect(LibraryCache.isBroken(by: DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: ""))))
    }

    @Test("저장하다 파일을 새로 만들면 디스크에 있다고 알던 벡터를 버리고 다시 받아야 한다")
    func savingIntoNewFileFetchesVectorsAgain() async throws {
        let server = try newServer()
        let host = FakeServer.start(server.handle)
        let cache = emptyCache()
        let first = library(host, cache)
        _ = try await first.refresh()
        await first.untilVectorsFilled()
        // 다시 켜면 벡터를 메모리에 읽지 않고, 디스크에 있다는 것만 안다.
        let restarted = library(host, cache)
        _ = try await restarted.current()
        await restarted.untilSavedSynced()
        await restarted.untilVectorsFilled()
        #expect(vectorRequests(host).count == 1)

        // 줄의 표가 없으면 바뀐 줄만 고치는 쓰기가 실패해 `save`가 파일을 지우고 새로 쓴다. 새 파일에는 벡터가 없다.
        let database = try SQLiteDatabase(path: cache.directory.appending(path: "library.sqlite").path())
        try database.execute("DROP TABLE items")
        server.changeElsewhere { seed in seed.library.photos[0].favorite.toggle() }
        _ = try await restarted.refresh()
        await restarted.untilVectorsFilled()
        #expect(vectorRequests(host).count == 2)
        #expect(await LibraryCache(directory: cache.directory).faceVectors() == onDisk(try vectorsBySeed()))
        #expect(try await restarted.comparableFaces().allSatisfy { !$0.hasEmbedding || $0.embedding != nil })
    }

    @Test("벡터를 받다 끊기면 받은 데까지 두고, 다음에 켤 때 남은 것만 이어 받아야 한다")
    func interruptedVectorsResume() async throws {
        let server = try newServer()
        let photoIds = server.photos.map(\.id)
        let count = HTTPLibrarySync.embeddingBatch + 500
        server.changeElsewhere { seed in
            seed.library.faces += (0..<count).map { index in
                Face(id: "face-bulk-\(index)", photoId: photoIds[index % photoIds.count], tagId: nil, embedding: [Double(index), 1])
            }
        }
        let vectorCalls = HitCount()
        let host = FakeServer.start { request in
            guard request.path == "/faces/embeddings" else { return server.handle(request) }
            vectorCalls.add()
            return vectorCalls.value == 2 ? .drop(.networkConnectionLost) : server.handle(request)
        }
        let cache = emptyCache()
        let first = library(host, cache)
        _ = try await first.refresh()
        await first.untilVectorsFilled()
        let kept = await LibraryCache(directory: cache.directory).faceVectorIds()
        #expect(kept.count == HTTPLibrarySync.embeddingBatch)
        let waiting = try await first.comparableFaces().filter { $0.hasEmbedding && $0.embedding == nil }
        #expect(!waiting.isEmpty)

        let restarted = library(host, cache)
        _ = try await restarted.current()
        await restarted.untilSavedSynced()
        await restarted.untilVectorsFilled()
        let resumed = try #require(vectorRequests(host).last)
        let asked = Set(resumed.json["ids"] as? [String] ?? [])
        #expect(asked.isDisjoint(with: kept))
        #expect(asked.count == waiting.count)
        #expect(try await restarted.comparableFaces().allSatisfy { !$0.hasEmbedding || $0.embedding != nil })
        #expect(try await restarted.comparableFaces().first { $0.id == "face-bulk-7" }?.embedding == [7, 1])
    }

    @Test("로그아웃하면 디스크의 벡터를 지우고 목록은 남겨, 다시 로그인하면 벡터만 다시 받아야 한다")
    func signOutForgetsVectors() async throws {
        let server = try newServer()
        let host = FakeServer.start(server.handle)
        let cache = emptyCache()
        let first = library(host, cache)
        _ = try await first.refresh()
        await first.untilVectorsFilled()
        #expect(await !LibraryCache(directory: cache.directory).faceVectorIds().isEmpty)

        await first.signOut()
        await first.endSession()
        let disk = LibraryCache(directory: cache.directory)
        #expect(await disk.faceVectorIds().isEmpty)
        #expect(await disk.load() != nil)

        _ = try await first.current()
        await first.untilSavedSynced()
        await first.untilVectorsFilled()
        #expect(vectorRequests(host).count == 2)
        #expect(fullFetches(host) == 1)
        #expect(try await first.comparableFaces().contains { $0.embedding?.isEmpty == false })
    }

    @Test("받는 중에 로그아웃하면 기기 등록 해제를 기다리는 사이 끝난 받기가 쓴 벡터도 지워야 한다")
    func signOutDuringFetchKeepsVectorsGone() async throws {
        let server = try newServer()
        let gate = Gate()
        let isGated = HitCount()
        let host = FakeServer.start { request in
            guard isGated.value == 1, request.path != "/faces/embeddings" else { return server.handle(request) }
            isGated.add()
            return .later {
                _ = await gate.enter()
                return server.handle(request)
            }
        }
        let cache = emptyCache()
        let first = library(host, cache)
        _ = try await first.refresh()
        await first.untilVectorsFilled()
        server.changeElsewhere { seed in seed.library.photos[0].favorite.toggle() }

        isGated.add()
        let fetching = Task { try? await first.refresh() }
        await gate.waitForCalls(1)
        // 기기 등록 해제를 기다리는 사이 받던 것이 끝나고, 버려진 받기를 기다리던 읽기가 다시 받아 벡터까지 채운다.
        await first.signOut {
            #expect(await LibraryCache(directory: cache.directory).faceVectorIds().isEmpty)
            await gate.open(1)
            _ = await fetching.value
            await first.untilSavedSynced()
            await first.untilVectorsFilled()
        }
        await first.untilVectorsFilled()
        #expect(await LibraryCache(directory: cache.directory).faceVectorIds().isEmpty)
    }

    @Test("embedding=0을 모르는 옛 서버면 목록에 든 벡터를 떼어 두고 벡터를 따로 묻지 않아야 한다")
    func oldServerVectorsInline() async throws {
        let server = try WriteServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let cache = emptyCache()
        let first = library(host, cache)
        let fetched = try await first.refresh()
        await first.untilVectorsFilled()
        #expect(fetched.faces.allSatisfy { $0.embedding == nil })
        #expect(vectorRequests(host).isEmpty)
        #expect(await LibraryCache(directory: cache.directory).faceVectors() == onDisk(try vectorsBySeed()))
    }
}
