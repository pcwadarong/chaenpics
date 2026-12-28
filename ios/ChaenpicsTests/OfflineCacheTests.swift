import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

/// 켜고 끌 수 있는 서버. 꺼져 있으면 연결하지 못한다.
final class ServerSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var down = false

    var isDown: Bool {
        get { lock.withLock { down } }
        set { lock.withLock { down = newValue } }
    }

    func wrap(_ handler: @escaping FakeServer.Handler) -> FakeServer.Handler {
        { [self] request in isDown ? .drop(.cannotConnectToHost) : handler(request) }
    }
}

/// 테스트마다 비어 있는 캐시 폴더. 앱을 다시 켠 것처럼 같은 폴더로 저장소를 다시 만든다.
private func emptyCache() -> LibraryCache {
    let directory = URL.temporaryDirectory.appending(path: "LibraryCacheTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    return LibraryCache(directory: directory)
}

private func favoriteOn(_ id: Photo.ID) -> [Photo.ID: PhotoEdits] { [id: PhotoEdits(favorite: true)] }

private func pendingFiles(_ host: String) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: pendingStore(host: host).directory.path())) ?? []
}

@Suite(.timeLimit(.minutes(1)))
struct OfflineLibraryTests {
    /// 폴더 지우기의 정리(`FolderDeleter.settle`)가 쓰는 목록. 서버에서 새로 받은 것만 주고,
    /// 닿지 못했거나, 서버가 거절했거나, 디스크에서 꺼냈으면 nil이다. 옛 목록으로 정하면 지우기를 끝없이 다시 보낸다.
    @Test func freshFolderIdsOnlyComeFromTheServer() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let refusal = ServerSwitch()
        let host = FakeServer.start(power.wrap { request in
            refusal.isDown ? .json(500, #"{"error":"internal"}"#) : server.handle(request)
        })
        let cache = emptyCache()
        let repository = makeRepository(host: host, cache: cache)
        let folderIds = Set(try await repository.folders().map(\.id))
        #expect(await repository.serverFolderIds() == folderIds)

        await repository.library.needsFetch()
        power.isDown = true
        _ = try await repository.allPhotos()
        #expect(await repository.serverFolderIds() == nil, "닿지 못했다")

        power.isDown = false
        _ = try await repository.allPhotos()
        #expect(await repository.serverFolderIds() == folderIds, "다시 닿았다")

        await repository.library.needsFetch()
        refusal.isDown = true
        _ = try await repository.allPhotos()
        #expect(await repository.serverFolderIds() == nil, "서버가 거절했다")

        refusal.isDown = false
        power.isDown = true
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        #expect(Set(try await restarted.folders().map(\.id)) == folderIds)
        #expect(await restarted.serverFolderIds() == nil, "디스크에서 꺼냈다")
    }

    /// 끝난 기준: 서버를 끈 채 앱을 다시 켜도 폴더와 사진 목록이 보인다.
    @Test func savedLibraryShowsAfterRestartWhileServerIsDown() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap { request in
            request.path == "/folders/inbox" ? .json(200, #"{"id":"folder-inbox"}"#) : server.handle(request)
        })
        let cache = emptyCache()
        let seed = try SeedServer()
        let first = makeRepository(host: host, cache: cache)
        _ = try await first.folders()
        _ = try await first.inboxFolderId()

        power.isDown = true
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))

        #expect(try await restarted.folders() == seed.library.folders)
        #expect(try await restarted.allPhotos() == seed.library.photos)
        #expect(try await restarted.tags() == seed.library.tags)
        // 홈 화면이 같이 읽는 받은 편지함의 id도 남아 있다.
        #expect(try await restarted.inboxFolderId() == "folder-inbox")
        let folder = try #require(seed.library.photos.first?.folderId)
        #expect(try await restarted.photos(in: folder) == seed.library.photos.filter { $0.folderId == folder })
        // 캐시를 두지 않으면 서버가 꺼졌을 때 읽지 못한다.
        await #expect(throws: APIError.unreachable(.cannotConnectToHost)) {
            try await makeRepository(host: host).folders()
        }
    }

    /// 목록이 끝까지 같은 시점으로 오지 않으면 디스크의 캐시를 바꾸지 않는다. 다음 읽기에서 다시 받는다.
    @Test func listsThatKeepChangingLeaveTheSavedLibrary() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap(server.handle))
        let cache = emptyCache()
        _ = try await makeRepository(host: host, cache: cache).allPhotos()
        // 캐시를 두지 않는 다른 기기가 바꾼다.
        _ = try await makeRepository(host: host).editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())

        server.keepChangingLists()
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        #expect(try await restarted.allPhotos().first { $0.id == "photo-02" }?.favorite == false)

        power.isDown = true
        let again = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        #expect(try await again.allPhotos().first { $0.id == "photo-02" }?.favorite == false)
    }

    /// 끝난 기준: 앱에서 바꾼 값이 다시 열어도 남는다. 쓴 바로 뒤에 서버가 꺼져 다시 받지 못해도 같다.
    @Test func writtenValueSurvivesRestartWhileServerIsDown() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap(server.handle))
        let cache = emptyCache()
        let repository = makeRepository(host: host, cache: cache)
        _ = try await repository.allPhotos()

        _ = try await repository.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        power.isDown = true
        // 서버가 꺼진 채로 읽어도 이번에 켠 뒤에 받아 둔 값에 바꾼 값이 들어 있다.
        #expect(try await repository.allPhotos().first { $0.id == "photo-02" }?.favorite == true)

        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        let photos = try await restarted.allPhotos()
        #expect(photos.first { $0.id == "photo-02" }?.favorite == true)
        #expect(photos.filter(\.favorite).count == server.photos.filter(\.favorite).count)
    }

    /// 디스크의 값을 본 화면에서 쓰려는데 서버의 값이 그 뒤에 바뀌었으면 보내지 않는다. 화면을 모두 새로 읽게 한 뒤에는 보낸다.
    @Test func outdatedCacheBlocksTheWriteUntilScreensAreReloaded() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap(server.handle))
        let cache = emptyCache()
        _ = try await makeRepository(host: host, cache: cache).allPhotos()
        _ = try await makeRepository(host: host).editPhotos(favoriteOn("photo-03"), confirmedCount: nil, changeId: PhotoChange.newId())
        let writes = server.writeLog.count

        power.isDown = true
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        #expect(try await restarted.allPhotos().first { $0.id == "photo-03" }?.favorite == false)
        await restarted.library.untilSavedSynced()
        power.isDown = false

        await #expect(throws: LibraryOutdated()) {
            try await restarted.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        // 다시 읽기 전에는 몇 번을 눌러도 같다.
        await #expect(throws: LibraryOutdated()) {
            try await restarted.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        #expect(server.writeLog.count == writes)
        #expect(pendingFiles(host).isEmpty)

        #expect(try await restarted.allPhotos().first { $0.id == "photo-03" }?.favorite == true)
        await restarted.acknowledgeReread()
        _ = try await restarted.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == true)
    }

    /// 디스크의 값을 보인 뒤 한 화면이 서버에서 새로 받아도 쓰기를 열지 않는다. 디스크의 값을 띄운 다른 화면이 아직 있을 수 있다.
    /// 그 화면이 옛 값을 본 채로 쓰면 서버의 새 값을 덮는다. 사용자가 화면을 모두 새로 읽게 하면 열고, 목록을 또 받지는 않는다.
    @Test func freshReadByOneScreenDoesNotOpenWritesUntilScreensAreReloaded() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap(server.handle))
        let cache = emptyCache()
        _ = try await makeRepository(host: host, cache: cache).allPhotos()
        _ = try await makeRepository(host: host).editPhotos(favoriteOn("photo-03"), confirmedCount: nil, changeId: PhotoChange.newId())

        power.isDown = true
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        _ = try await restarted.allPhotos()
        await restarted.library.untilSavedSynced()
        power.isDown = false
        #expect(try await restarted.allPhotos().first { $0.id == "photo-03" }?.favorite == true)
        let photoPages = { FakeServer.requests(host).filter { $0.httpMethod == "GET" && $0.path == "/photos" }.count }
        let before = photoPages()
        #expect(await restarted.state().mustReread)

        await #expect(throws: LibraryOutdated()) {
            try await restarted.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        await restarted.acknowledgeReread()
        #expect(await restarted.state().mustReread == false)
        _ = try await restarted.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())

        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == true)
        #expect(photoPages() == before)
    }

    /// 쓴 뒤에 전체 받기가 먼저 끝났으면 쓰기의 답(더 옛 값)으로 덮지 않는다. 메모리도 디스크도 받은 값 그대로다.
    @Test func writeReplyDoesNotCoverALaterFetch() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let cache = emptyCache()
        let library = HTTPLibrarySync(client: makeClient(host: host), cache: cache, outsideWrites: { 0 })
        var older = try await library.refresh().photos[1]
        older.favorite.toggle()

        _ = try await library.whileWriting { 0 }
        let fresh = try await library.refresh()
        await library.apply(LibraryPatch(photos: [older]))

        #expect(try await library.current() == fresh.visible)
        #expect(await LibraryCache(directory: cache.directory).load() == fresh)
    }

    /// 켜 둔 채 서버에 닿지 못해 메모리의 옛 값을 보였어도 디스크의 값과 같다. 서버가 그 뒤에 바뀌었으면 쓰기를 막고,
    /// 서버에 닿지 못하면 변경 파일을 남기지 않는다.
    @Test func oldValueInMemoryAlsoBlocksTheWrite() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap(server.handle))
        let repository = makeRepository(host: host)
        _ = try await repository.allPhotos()
        _ = try await makeRepository(host: host).editPhotos(favoriteOn("photo-03"), confirmedCount: nil, changeId: PhotoChange.newId())

        power.isDown = true
        #expect(try await repository.allPhotosAfterFetching().first { $0.id == "photo-03" }?.favorite == false)
        await #expect(throws: APIError.unreachable(.cannotConnectToHost)) {
            try await repository.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        #expect(pendingFiles(host).isEmpty)

        power.isDown = false
        await #expect(throws: LibraryOutdated()) {
            try await repository.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == false)
    }

    /// 서버의 `revision`이 디스크의 것과 같으면 화면이 본 값이 서버와 같다. 막지 않는다.
    @Test func cacheWithTheServersRevisionLetsTheWriteThrough() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap(server.handle))
        let cache = emptyCache()
        _ = try await makeRepository(host: host, cache: cache).allPhotos()

        power.isDown = true
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        _ = try await restarted.allPhotos()
        await restarted.library.untilSavedSynced()
        power.isDown = false

        _ = try await restarted.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == true)
    }

    /// 디스크의 값을 본 채로 서버에 닿지 못하면 아무것도 보내지 않고 남기지도 않는다. 나중에 몰래 보내지 않는다.
    @Test func writeFromTheCacheWhileServerIsDownLeavesNothing() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap(server.handle))
        let cache = emptyCache()
        _ = try await makeRepository(host: host, cache: cache).allPhotos()

        power.isDown = true
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        _ = try await restarted.allPhotos()
        await restarted.library.untilSavedSynced()

        await #expect(throws: APIError.unreachable(.cannotConnectToHost)) {
            try await restarted.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        #expect(server.writeLog.isEmpty)
        #expect(pendingFiles(host).isEmpty)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct LibraryCacheTests {
    private static func library() throws -> HTTPLibrary {
        let seed = try SeedServer()
        let mock = seed.library
        let trashed = TrashedPhoto(
            photo: seed.trashed[0].photo, deletedAt: seed.trashed[0].photo.deletedAt!,
            purgeRequestedAt: seed.trashed[0].purgeRequestedAt, isPurging: true, purgeError: .originalRemains
        )
        return HTTPLibrary(
            faces: mock.faces, hidden: mock.dismissedSuggestions,
            dismissed: [DismissedCleanupItem(id: .init(kind: .screenshot, targetId: mock.photos[0].id), dismissedAt: .init(timeIntervalSince1970: 1_800_000_000))],
            photoTags: mock.photoTags, memos: mock.memos, links: mock.links, similarMembers: mock.similarMembers,
            similarGroups: mock.similarGroups, tags: mock.tags, photos: mock.photos, trashed: [trashed],
            folders: mock.folders, revision: "r7"
        )
    }

    @Test func savedLibraryReadsBackTheSame() async throws {
        let library = try Self.library()
        let cache = emptyCache()
        #expect(await cache.load() == nil)

        #expect(await cache.save(library))
        // 같은 값이면 다시 쓰지 않는다.
        #expect(await !cache.save(library))

        #expect(await LibraryCache(directory: cache.directory).load() == library)
    }

    /// 읽지 못하는 파일은 지우고 없는 것으로 본다. 서버에서 다시 받으면 된다.
    @Test func unreadableFileIsRemoved() async throws {
        let cache = emptyCache()
        try FileManager.default.createDirectory(at: cache.directory, withIntermediateDirectories: true)
        let file = cache.directory.appending(path: "library.sqlite")
        try Data("not a database".utf8).write(to: file)

        #expect(await cache.load() == nil)
        // 깨진 내용은 남지 않는다. 그 자리에 빈 캐시를 새로 만든다.
        #expect(try Data(contentsOf: file) != Data("not a database".utf8))
        #expect(await cache.save(try Self.library()))
    }

    /// 서버에 늘 닿아 읽기(`load`)를 거치지 않아도, 저장할 때 깨진 파일을 치우고 새로 만든다.
    /// 치우지 않으면 저장이 매번 실패해 서버가 꺼진 날 보여줄 캐시가 없다.
    @Test func saveReplacesAnUnreadableFile() async throws {
        let cache = emptyCache()
        try FileManager.default.createDirectory(at: cache.directory, withIntermediateDirectories: true)
        try Data("not a database".utf8).write(to: cache.directory.appending(path: "library.sqlite"))
        let library = try Self.library()

        #expect(await cache.save(library))
        #expect(await LibraryCache(directory: cache.directory).load() == library)
    }

    /// 표를 만들다 꺼져 `meta`만 있고 버전이 0인 파일도 같다.
    @Test func saveReplacesAHalfMadeFile() async throws {
        let cache = emptyCache()
        try FileManager.default.createDirectory(at: cache.directory, withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: cache.directory.appending(path: "library.sqlite").path())
        try database.execute("CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        let library = try Self.library()

        #expect(await cache.save(library))
        #expect(await LibraryCache(directory: cache.directory).load() == library)
    }

    /// 다른 모양으로 쓴 파일은 지우고 다시 만든다.
    @Test func otherSchemaVersionIsDropped() async throws {
        let cache = emptyCache()
        #expect(await cache.save(try Self.library()))
        let database = try SQLiteDatabase(path: cache.directory.appending(path: "library.sqlite").path())
        try database.execute("PRAGMA user_version = 99")

        #expect(await LibraryCache(directory: cache.directory).load() == nil)
    }

    /// 이 앱이 쓴 답은 메모리와 디스크에 같은 자리로 들어간다.
    @Test func patchLandsInTheSamePlaceInMemoryAndOnDisk() async throws {
        let library = try Self.library()
        let cache = emptyCache()
        #expect(await cache.save(library))
        let thrown = library.trashed[0]
        var restored = thrown.photo
        restored.deletedAt = nil
        var trashedNow = library.photos[1]
        trashedNow.deletedAt = Date(timeIntervalSince1970: 1_900_000_000)
        var favorite = library.photos[2]
        favorite.favorite.toggle()
        let folder = Folder(
            id: "folder-new", parentId: nil, name: "새 폴더", sortOrder: 99, coverPhotoId: nil, offlinePinned: false,
            updatedAt: Date(timeIntervalSince1970: 1_900_000_000)
        )
        let patch = LibraryPatch(photos: [restored, trashedNow, favorite], folders: [folder])

        let patched = library.applying(patch)
        await cache.apply(
            patch, trashed: patched.trashed, faces: patched.faces, hidden: patched.hidden,
            similarGroups: patched.similarGroups, similarMembers: patched.similarMembers
        )

        #expect(patched.photos.map(\.id) == library.photos.map(\.id).filter { $0 != trashedNow.id } + [restored.id])
        #expect(patched.photos.first { $0.id == favorite.id } == favorite)
        #expect(patched.trashed.map(\.id) == [trashedNow.id])
        #expect(patched.folders.last == folder)
        #expect(await LibraryCache(directory: cache.directory).load() == patched)

        // 완전히 지운 사진은 휴지통에서 빠진다.
        let purged = patched.applying(LibraryPatch(purgedIds: [trashedNow.id]))
        await cache.apply(
            LibraryPatch(purgedIds: [trashedNow.id]), trashed: purged.trashed, faces: purged.faces, hidden: purged.hidden,
            similarGroups: purged.similarGroups, similarMembers: purged.similarMembers
        )
        #expect(purged.trashed.isEmpty)
        #expect(await LibraryCache(directory: cache.directory).load() == purged)

        // 다음에 받은 값이 `revision`과 사진 한 장만 다르면 그 목록만 다시 쓴다. 읽으면 받은 값 그대로다.
        var next = purged
        next.photos[0].favorite.toggle()
        next = HTTPLibrary(
            faces: next.faces, hidden: next.hidden, dismissed: next.dismissed, photoTags: next.photoTags, memos: next.memos,
            links: next.links, similarMembers: next.similarMembers, similarGroups: next.similarGroups, tags: next.tags,
            photos: next.photos, trashed: next.trashed, folders: next.folders, revision: "r8"
        )
        #expect(await cache.save(next))
        #expect(await LibraryCache(directory: cache.directory).load() == next)
    }

    /// 여러 장을 한꺼번에 버리면 메모리와 디스크 모두 답의 순서대로 휴지통 맨 앞에 선다.
    @Test func trashingSeveralKeepsTheSameOrderOnDisk() async throws {
        let library = try Self.library()
        let cache = emptyCache()
        #expect(await cache.save(library))
        let thrown = library.photos[1...3].map { photo in
            var photo = photo
            photo.deletedAt = Date(timeIntervalSince1970: 1_900_000_000)
            return photo
        }
        let patch = LibraryPatch(photos: thrown)

        let patched = library.applying(patch)
        await cache.apply(
            patch, trashed: patched.trashed, faces: patched.faces, hidden: patched.hidden,
            similarGroups: patched.similarGroups, similarMembers: patched.similarMembers
        )

        #expect(patched.trashed.map(\.id) == thrown.map(\.id) + library.trashed.map(\.id))
        #expect(await LibraryCache(directory: cache.directory).load() == patched)
    }

    /// 휴지통에서 그대로 있는 사진의 값만 바뀌면 비우기 상태를 지킨다.
    @Test func patchKeepsPurgeStateOfTheSameTrash() throws {
        let library = try Self.library()
        var photo = library.trashed[0].photo
        photo.favorite.toggle()

        let patched = library.applying(LibraryPatch(photos: [photo]))

        #expect(patched.trashed[0].photo == photo)
        #expect(patched.trashed[0].isPurging && patched.trashed[0].purgeError == .originalRemains)
    }

    /// 태그, 메모, 링크, 다시 추천 안 함의 답도 메모리와 디스크에 같은 값으로 들어간다.
    /// 주인의 줄을 범위로 지우므로, id가 다른 id의 앞부분인 사진(`photo-4`와 `photo-40`)의 줄은 지우지 않는다.
    @Test func attachmentPatchLandsTheSameInMemoryAndOnDiskAndOnlyForItsOwners() async throws {
        var library = try Self.library()
        let at = Date(timeIntervalSince1970: 1_900_000_000)
        library.memos += [
            Memo(id: "memo-short", targetKind: .photo, targetId: "photo-4", body: "짧은 id", updatedAt: at),
        ]
        library.photoTags += [PhotoTag(photoId: "photo-4", tagId: "tag-sea")]
        let cache = emptyCache()
        #expect(await cache.save(library))
        let photo40Tags = library.photoTags.filter { $0.photoId == "photo-40" }
        let newTag = Tag(id: "tag-new", kind: .topic, name: "바람", status: .temporary, createdAt: at)
        var fixed = try #require(library.tags.first { $0.id == "tag-calm" })
        fixed.status = .fixed
        let memo = Memo(id: "memo-new", targetKind: .day, targetId: "2026-10-02", body: "새 글", updatedAt: at)
        let screenshot = DismissedCleanupItem.ID(kind: .screenshot, targetId: library.photos[0].id)
        let video = DismissedCleanupItem.ID(kind: .largeVideo, targetId: "photo-40")
        let patch = LibraryPatch(
            tags: [newTag, fixed], removedTagIds: ["tag-wave"],
            photoTagsOf: ["photo-4"], photoTags: [PhotoTag(photoId: "photo-4", tagId: "tag-new")],
            memoOwners: [.photo("photo-4"), .day("2026-10-02")], memos: [memo],
            linksOf: ["photo-21"], links: [],
            dismissed: [screenshot: nil, video: at]
        )

        let patched = library.applying(patch)
        await cache.apply(
            patch, trashed: patched.trashed, faces: patched.faces, hidden: patched.hidden,
            similarGroups: patched.similarGroups, similarMembers: patched.similarMembers
        )

        #expect(await LibraryCache(directory: cache.directory).load() == patched)
        #expect(patched.tags.last == newTag && patched.tags.contains(fixed) && !patched.tags.contains { $0.id == "tag-wave" })
        #expect(patched.photoTags.filter { $0.photoId == "photo-4" } == [PhotoTag(photoId: "photo-4", tagId: "tag-new")])
        #expect(patched.photoTags.filter { $0.photoId == "photo-40" } == photo40Tags)
        #expect(patched.memos.filter { $0.targetId == "photo-4" }.isEmpty)
        #expect(patched.memos.filter { $0.targetKind == .day } == [memo])
        #expect(patched.memos.contains { $0.targetId == "photo-40" })
        #expect(!patched.links.contains { $0.photoId == "photo-21" } && patched.links.contains { $0.photoId == "photo-40" })
        #expect(patched.dismissed == [DismissedCleanupItem(id: video, dismissedAt: at)])
    }

    /// 끝까지 받은 적이 없으면 쓰기의 답만으로 캐시를 만들지 않는다. 그러면 목록의 일부만 있는 캐시가 된다.
    @Test func patchWithoutSavedLibraryWritesNothing() async throws {
        let library = try Self.library()
        let cache = emptyCache()

        await cache.apply(
            LibraryPatch(photos: [library.photos[0]]), trashed: [], faces: [], hidden: [], similarGroups: [], similarMembers: []
        )

        #expect(await cache.load() == nil)
    }

    /// 다른 서버의 캐시면 사진 id가 같아도 다른 사진이라 썸네일까지 지운다. 같은 서버면 그대로 둔다.
    @Test func claimClearsAnotherServersCache() async throws {
        let cache = emptyCache()
        let thumbs = URL.temporaryDirectory.appending(path: "LibraryCacheThumbs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: thumbs, withIntermediateDirectories: true)
        let local = URL(string: "http://localhost:8787")!

        LibraryCache.claim(cache.directory, for: local, clearing: [thumbs])
        #expect(await cache.save(try Self.library()))
        try FileManager.default.createDirectory(at: thumbs, withIntermediateDirectories: true)
        LibraryCache.claim(cache.directory, for: local, clearing: [thumbs])
        #expect(await LibraryCache(directory: cache.directory).load() != nil)
        #expect(try cache.directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        LibraryCache.claim(cache.directory, for: URL(string: "http://other.test")!, clearing: [thumbs])
        #expect(await LibraryCache(directory: cache.directory).load() == nil)
        #expect(!FileManager.default.fileExists(atPath: thumbs.path()))
    }
}

@Suite(.timeLimit(.minutes(1)))
struct PhotoFileCacheTests {
    private func makeFiles() -> PhotoFileCache {
        let root = URL.temporaryDirectory.appending(path: "PhotoFileCacheRules-\(UUID().uuidString)")
        return PhotoFileCache(kept: root.appending(path: "kept"), purgeable: root.appending(path: "purgeable"))
    }

    private func put(_ files: PhotoFileCache, _ id: Photo.ID, _ file: PhotoFileCache.File, bytes: Int = 10) throws {
        try files.prepare(file)
        try Data(count: bytes).write(to: files.url(of: id, sha256: testContentHash(id), file))
    }

    private func exists(_ files: PhotoFileCache, _ id: Photo.ID, _ file: PhotoFileCache.File) -> Bool {
        FileManager.default.fileExists(atPath: files.url(of: id, sha256: testContentHash(id), file).path())
    }

    @Test func smallThumbnailsAreKeptAndLargeOnesArePurgeable() {
        let files = makeFiles()
        #expect(files.url(of: "photo-01", sha256: "aa", .thumbSm).path().hasPrefix(files.kept.path()))
        #expect(files.url(of: "photo-01", sha256: "aa", .thumbLg).path().hasPrefix(files.purgeable.path()))
        #expect(files.url(of: "photo-01", sha256: "aa", .original).path().hasPrefix(files.purgeable.path()))
        #expect(PhotoFileCache.standard.kept.path().hasPrefix(LibraryCache.standardDirectory.path()))
    }

    /// 목록에서 빠진 사진의 작은 썸네일만 지운다. 큰 썸네일은 크기 한도로만 지운다.
    @Test func removesSmallThumbnailsOfPhotosNoLongerListed() throws {
        let files = makeFiles()
        try put(files, "photo-01", .thumbSm)
        try put(files, "photo-02", .thumbSm)
        try put(files, "photo-02", .thumbLg)

        files.removeAll(except: ["photo-01"])

        #expect(exists(files, "photo-01", .thumbSm))
        #expect(!exists(files, "photo-02", .thumbSm))
        #expect(exists(files, "photo-02", .thumbLg))
    }

    /// 받은 순서가 아니라 마지막으로 본 순서로 지운다. 먼저 받았어도 방금 다시 본 사진은 남는다.
    @Test func largeThumbnailsOverTheLimitGoLeastRecentlySeenFirst() throws {
        let files = makeFiles()
        for index in 0..<4 {
            try put(files, "photo-0\(index)", .thumbLg, bytes: 100)
            // 본 때(수정 시각)로 순서를 정하므로 같은 시각이 되지 않게 한다.
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(index))],
                ofItemAtPath: files.url(of: "photo-0\(index)", sha256: testContentHash("photo-0\(index)"), .thumbLg).path()
            )
        }
        // 가장 먼저 받은 사진을 다시 본다.
        #expect(files.existing("photo-00", sha256: testContentHash("photo-00"), .thumbLg) != nil)

        files.trimLarge(to: 250)

        #expect((0..<4).map { exists(files, "photo-0\($0)", .thumbLg) } == [true, false, false, true])
    }

    @Test func largeLimitIsOneGigabyte() {
        #expect(PhotoFileCache.largeLimit == 1024 * 1024 * 1024)
        #expect(PhotoFileCache.originalLimit == 500 * 1024 * 1024)
        #expect(PhotoFileCache.originalCount == 20)
    }

    /// 끝난 기준: 한 번 본 작은 썸네일은 서버를 끈 채 다시 켜도 보인다.
    @Test func seenThumbnailShowsAfterRestartWhileServerIsDown() async throws {
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap { request in
            request.url!.host()!.hasPrefix("r2.")
                ? .file(200, contentType: "image/jpeg", jpeg)
                : .redirect(to: URL(string: "http://r2.\(request.url!.host()!)/bucket/thumb.jpg")!)
        })
        let files = makeFiles()
        _ = try await makeRepository(host: host, files: files).thumbnail(for: "photo-01", size: .small)

        power.isDown = true
        let image = try await makeRepository(host: host, files: files).thumbnail(for: "photo-01", size: .small)
        #expect(image.size.width > 0)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1)))
struct ThumbnailViewTests {
    /// 다시 연결 버튼 대신 `serverReloads`를 올린다.
    private struct Reconnecting: View {
        let repository: any PhotoRepository
        @State private var reloads = 0

        var body: some View {
            VStack {
                ThumbnailView(photoId: "photo-01", editJson: nil, repository: repository).frame(width: 40, height: 40)
                Button("다시 연결") { reloads += 1 }
            }
            .environment(\.serverReloads, reloads)
        }
    }

    /// 서버가 꺼져 못 받은 칸은 다시 연결하면 화면을 나가지 않아도 다시 받는다. 그림을 받은 칸은 다시 묻지 않는다.
    @Test func missingThumbnailIsReadAgainAfterReconnecting() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: try .load()), thumbnailStep: { $0 == 1 ? .fail : .normal })
        let screen = try HostedScreen(Reconnecting(repository: repository))
        try await waitUntil { await repository.thumbnailReads.count == 1 }

        try await screen.tap("다시 연결")
        try await waitUntil { await repository.thumbnailsReturned.count == 1 }
        // 돌려받은 그림을 칸에 넣는 것은 메인 스레드의 다음 차례다. 넣기 전에 누르면 아직 그림이 없는 칸이다.
        try await Task.sleep(for: .milliseconds(100))

        try await screen.tap("다시 연결")
        // 없어야 하는 읽기라 끝나는 때를 기다릴 수 없다. 다시 읽는다면 이 안에 시작한다.
        try await Task.sleep(for: .milliseconds(300))
        #expect(await repository.thumbnailReads.count == 2)
    }
}
