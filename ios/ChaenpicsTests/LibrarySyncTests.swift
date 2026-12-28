import Foundation
import Testing
@testable import Chaenpics

/// 목록 전체를 다시 받는 때(docs/CACHING.md 5-1, 9 "PR 1에서 정한 것").
/// 답으로 고칠 수 있는 쓰기 뒤에는 받지 않고, 답이 다 담지 못하거나 답을 못 받은 쓰기 뒤에만 다음 읽기가 받는다.
@Suite(.timeLimit(.minutes(1)))
struct LibrarySyncTests {
    /// `/faces`의 첫 장은 전체 받기마다 한 번 나간다.
    private static func fullFetches(_ host: String) -> Int {
        FakeServer.requests(host).filter { $0.path == "/faces" && $0.url!.query() == nil }.count
    }

    /// 한 장씩 물은 사진(`GET /photos/:id`).
    private static func photoReads(_ host: String) -> [String] {
        FakeServer.requests(host)
            .filter { $0.httpMethod == "GET" && $0.path.hasPrefix("/photos/") && $0.path != "/photos/trash" }
            .map { String($0.path.dropFirst("/photos/".count)) }
    }

    private static func favorite(_ ids: [Photo.ID]) -> [Photo.ID: PhotoEdits] {
        Dictionary(uniqueKeysWithValues: ids.map { ($0, PhotoEdits(favorite: true)) })
    }

    @Test("답을 받은 쓰기를 여러 번 해도 목록 전체를 다시 받지 않고, 다음 읽기가 답의 값을 보여야 한다")
    func answeredWritesDoNotRefetch() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        _ = try await repository.allPhotos()

        // 장소 이름 채우기처럼 같은 길로 여러 번 보낸다.
        for id in ["photo-02", "photo-03", "photo-04"] {
            _ = try await repository.editPhotos(Self.favorite([id]), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        let photos = try await repository.allPhotos()

        #expect(Self.fullFetches(host) == 1)
        let favorites = photos.filter { ["photo-02", "photo-03", "photo-04"].contains($0.id) }.map(\.favorite)
        #expect(favorites == [true, true, true])
    }

    @Test("답을 못 받은 쓰기 뒤에는 다음 읽기가 목록 전체를 다시 받아야 한다")
    func unansweredWriteRefetches() async throws {
        let server = try WriteServer()
        server.setMode { _, _ in .saveThenDrop }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        _ = try await repository.allPhotos()

        await #expect(throws: APIError.self) {
            try await repository.editPhotos(Self.favorite(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        let photos = try await repository.allPhotos()

        #expect(Self.fullFetches(host) == 2)
        #expect(photos.first { $0.id == "photo-02" }?.favorite == true, "저장은 됐으니 서버의 값이 보여야 한다")
    }

    @Test("서버가 거절한 쓰기 뒤에는 다음 읽기가 다시 받아야 한다. 받아 둔 값이 서버와 달라 거절됐을 수 있다")
    func refusedWriteRefetches() async throws {
        let server = try WriteServer()
        server.setMode { _, _ in .reply(409, #"{"error":"photo_purging","photo_ids":["photo-02"]}"#) }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        _ = try await repository.allPhotos()

        await #expect(throws: PhotoRepositoryError.self) {
            try await repository.editPhotos(Self.favorite(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        _ = try await repository.allPhotos()

        #expect(Self.fullFetches(host) == 2)
    }

    @Test("되돌리기는 답이 되살린 얼굴과 태그를 다 담지 못해 다음 읽기가 다시 받아야 한다")
    func undoRefetches() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        _ = try await repository.allPhotos()
        let change = try await repository.editPhotos(Self.favorite(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())
        #expect(Self.fullFetches(host) == 1)

        _ = try await repository.undoChange(id: try #require(change.id), confirmedCount: nil)
        _ = try await repository.allPhotos()
        _ = try await repository.tags()

        #expect(Self.fullFetches(host) == 2)
    }

    @Test("사진 올리기가 서버에 사진을 기록하면 받은 지 간격이 지난 다음 읽기가 한 번 다시 받아야 한다")
    func recordedUploadRefetchesOnce() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let uploads = UploadCount()
        let repository = makeRepository(host: host, outsideWrites: { uploads.value }, outsideWriteGap: .zero)
        _ = try await repository.allPhotos()

        uploads.add()
        _ = try await repository.allPhotos()
        _ = try await repository.allPhotos()

        #expect(Self.fullFetches(host) == 2)
    }

    @Test("올리는 동안에는 간격 안의 화면 읽기가 다시 받지 않고, 간격이 차면 읽지 않아도 한 번 받아 새 사진이 보여야 한다")
    func uploadsRefetchAtMostOncePerGap() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let uploads = UploadCount()
        let repository = makeRepository(host: host, outsideWrites: { uploads.value }, outsideWriteGap: .milliseconds(500))
        _ = try await repository.allPhotos()

        for _ in 0..<5 {
            uploads.add()
            _ = try await repository.allPhotos()
        }
        #expect(Self.fullFetches(host) == 1)

        // 마지막 올리기 뒤 화면이 더 읽지 않아도 간격이 차면 받고, 떠 있는 화면에 다시 읽으라고 알린다.
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while await repository.state().backgroundSyncs == 0, clock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        #expect(Self.fullFetches(host) == 2)
        #expect(await repository.state().backgroundSyncs == 1)
        _ = try await repository.allPhotos()
        #expect(Self.fullFetches(host) == 2)
    }

    @Test("여러 장을 바꾸기 직전에는 고른 사진만 서버에 묻고 목록 전체는 받지 않아야 한다")
    @MainActor func batchCheckAsksOnlyTheChosenPhotos() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let editor = PhotoEditor(repository: repository)
        let photos = try await repository.allPhotos().filter { ["photo-02", "photo-03"].contains($0.id) }
        _ = try await repository.editPhotos(Self.favorite(["photo-05"]), confirmedCount: nil, changeId: PhotoChange.newId())

        try await editor.check(BatchTarget(action: .move(to: try #require(try await repository.folders().first)), photos: photos))

        #expect(Self.fullFetches(host) == 1)
        #expect(Set(Self.photoReads(host)) == ["photo-02", "photo-03"])
    }

    @Test("다른 기기가 그사이 휴지통에 넣은 사진은 바꾸기 직전의 확인에서 걸러지고, 다음 읽기가 다시 받아야 한다")
    @MainActor func batchCheckCatchesAnotherDevicesChange() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let editor = PhotoEditor(repository: repository)
        let photos = try await repository.allPhotos().filter { ["photo-02", "photo-03"].contains($0.id) }

        server.changeElsewhere { seed in
            let index = seed.library.photos.firstIndex { $0.id == "photo-03" }!
            var photo = seed.library.photos.remove(at: index)
            photo.deletedAt = Date(timeIntervalSince1970: 1_800_000_000)
            seed.trashed.append(TrashRow(photo: photo))
        }
        let error = try await #require(throws: BatchTargetChangedError.self) {
            try await editor.check(BatchTarget.favorites(of: photos))
        }
        #expect(error.target.photos.map(\.id) == ["photo-02"])

        _ = try await repository.allPhotos()
        #expect(Self.fullFetches(host) == 2)
        #expect(server.writeLog.isEmpty)
    }

    @Test("고른 사진이 한 장씩 묻기에 너무 많으면 목록 전체를 한 번 받아 견줘야 한다")
    func manyPhotosAreCheckedWithOneFullFetch() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        _ = try await repository.allPhotos()
        let ids = Set((0...HTTPPhotoRepository.perPhotoCheckLimit).map { "missing-\($0)" }).union(["photo-02"])

        let photos = try await repository.currentPhotos(ids)

        #expect(photos.map(\.id) == ["photo-02"])
        #expect(Self.fullFetches(host) == 2)
        #expect(Self.photoReads(host).isEmpty)
    }

    @Test("태그는 한 장의 답에 없어서 바꾸기 직전에 지금처럼 목록 전체를 받아야 한다")
    @MainActor func tagCheckStillFetchesEverything() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let editor = PhotoEditor(repository: repository)
        let photos = try await repository.allPhotos().filter { ["photo-02", "photo-03"].contains($0.id) }
        let tag = try #require(try await repository.tags().first)

        // 붙은 태그를 비워 둔 대상이라 다르다고 거절될 수 있다. 여기서는 무엇을 받았는지만 본다.
        try? await editor.check(BatchTarget(action: .tags(adding: [tag], removing: []), photos: photos))

        #expect(Self.fullFetches(host) == 2)
        #expect(Self.photoReads(host).isEmpty)
    }

    @Test("앱이 앞에 있으면 앞의 받기에서 간격이 지나고 쓰기가 멈춘 뒤에 뒤에서 받고, 화면이 다시 읽게 알려야 한다")
    func backgroundSyncWaitsForTheIntervalAndQuietWrites() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host, syncInterval: .milliseconds(400), quietDelay: .milliseconds(300))
        _ = try await repository.allPhotos()
        await repository.setActive(true)

        // 간격 안에서는 받지 않는다. 앱을 자주 오가도 같다.
        await repository.setActive(false)
        await repository.setActive(true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(Self.fullFetches(host) == 1)

        // 간격이 지나도 쓰기가 이어지는 동안은 미룬다.
        let writing = ContinuousClock.now
        for id in ["photo-02", "photo-03", "photo-04", "photo-05"] {
            _ = try await repository.editPhotos(Self.favorite([id]), confirmedCount: nil, changeId: PhotoChange.newId())
            try await Task.sleep(for: .milliseconds(120))
        }
        if ContinuousClock.now - writing < .milliseconds(700) { #expect(Self.fullFetches(host) == 1) }

        let deadline = ContinuousClock.now + .seconds(5)
        while await repository.state().backgroundSyncs < 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        // 뒤로 가면 멈춘다.
        await repository.setActive(false)
        let synced = await repository.state().backgroundSyncs
        #expect(synced >= 1)
        #expect(Self.fullFetches(host) == 1 + synced)
        try await Task.sleep(for: .milliseconds(600))
        #expect(Self.fullFetches(host) == 1 + synced)
    }

    @Test("뒤에서 받은 수가 늘면 떠 있는 화면이 다시 읽고, 당겨서 새로 고치면 간격과 상관없이 받아야 한다")
    @MainActor func screensRereadAfterBackgroundSyncAndPullToRefresh() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host, syncInterval: .milliseconds(200), quietDelay: .zero)
        _ = try await repository.allPhotos()
        let model = ServerStatusModel(connection: repository)
        await model.refresh()
        #expect(model.reloads == 0)

        await model.pullToRefresh()
        #expect(Self.fullFetches(host) == 2)
        #expect(model.reloads == 1)

        // 뒤에서 받은 값이 달라야 화면이 다시 읽는다. 같으면 받기만 하고 알리지 않는다.
        server.changeElsewhere { $0.library.photos[0].favorite.toggle() }
        await repository.setActive(true)
        let deadline = ContinuousClock.now + .seconds(5)
        while await repository.state().backgroundSyncs < 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        await repository.setActive(false)
        await model.refresh()
        #expect(model.reloads == 2)
        await model.refresh()
        #expect(model.reloads == 2)
    }
}

/// 테스트가 올린 사진 수를 따로 센다(`OutsideWrites`).
private final class UploadCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
