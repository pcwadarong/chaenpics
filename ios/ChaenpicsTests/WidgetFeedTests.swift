import Foundation
import Testing
import UIKit
@testable import Chaenpics

private let today = "2026-12-22"
private let stackIds: Set<Photo.ID> = ["photo-45", "photo-46", "photo-47", "photo-48", "photo-49"]

private extension MockLibrary {
    func builder(similarGroups: [SimilarGroup]? = nil, hiddenTagIds: Set<Chaenpics.Tag.ID> = []) -> WidgetFeedBuilder {
        WidgetFeedBuilder(
            folders: folders, photos: photos, tags: tags, photoTags: photoTags,
            similarGroups: similarGroups ?? self.similarGroups, similarMembers: similarMembers, hiddenTagIds: hiddenTagIds
        )
    }

    /// `id`와 같이 찍은 RAW를 같은 묶음 번호로 더한다. RAW를 앞에 둬서 표지를 순서가 아니라 형식으로 고르는지 본다.
    @discardableResult
    mutating func addRaw(to id: Photo.ID) throws -> Photo.ID {
        let index = try #require(photos.firstIndex { $0.id == id })
        photos[index].bundleId = "bundle-\(id)"
        let sha256 = String(repeating: "cd", count: 32)
        let raw = try photos[index].changing(id: "\(id)-raw", [
            "mime": "image/x-adobe-dng", "fileName": "IMG_0001.DNG", "sha256": sha256, "r2Key": "originals/\(sha256).dng",
        ])
        photos.insert(raw, at: index)
        return raw.id
    }

    /// `takenAt`의 시각에 찍은 사진으로 바꾼다. 시차는 분 단위다.
    mutating func retake(_ id: Photo.ID, at takenAt: String, tzOffset: Int = 540) throws {
        let index = try #require(photos.firstIndex { $0.id == id })
        let date = try Date(takenAt, strategy: .iso8601)
        photos[index] = try photos[index].changing(id: id, [
            "takenAtOriginal": date.timeIntervalSinceReferenceDate, "takenAtOverride": nil, "tzOffset": tzOffset,
        ])
    }
}

private extension [WidgetFeedBuilder.Draft] {
    func draft(_ source: WidgetSource) throws -> WidgetFeedBuilder.Draft { try #require(first { $0.source == source }) }
}

private extension WidgetFeedBuilder.Draft {
    var allIds: Set<Photo.ID> { Set((onThisDay + picks).map(\.id)) }
}

/// 고른 곳마다 어떤 사진을 어떤 순서로 넣는지.
struct WidgetFeedBuilderTests {
    private var library: MockLibrary

    init() throws { library = try .load() }

    @Test("위젯 편집에 쓸 폴더 이름에는 상위 폴더 이름이 붙어야 한다")
    func folderChoiceTitles() throws {
        let drafts = library.builder().drafts(today: today)
        #expect(try drafts.draft(.folder(id: "folder-jeju-day1")).choiceTitle == "여행 / 2026.10 제주 / 1일차")
        #expect(try drafts.draft(.folder(id: "folder-travel")).choiceTitle == "여행")
        // 위젯 화면에 쓰는 이름은 그대로다.
        #expect(try drafts.draft(.folder(id: "folder-jeju-day1")).title == "1일차")
        #expect(try drafts.draft(.favorites).choiceTitle == nil)
    }

    @Test("즐겨찾기, 모든 폴더, 모든 태그의 목록이 즐겨찾기부터 나와야 한다")
    func listsEverySource() {
        let drafts = library.builder().drafts(today: today)
        #expect(drafts.first?.source == .favorites)
        #expect(drafts.first?.title == "즐겨찾기")
        #expect(drafts.count == 1 + library.folders.count + library.tags.count)
    }

    @Test("휴지통에 있는 사진은 즐겨찾기여도 목록에서 빠져야 한다")
    func leavesOutTrash() throws {
        var library = library
        let index = try #require(library.photos.firstIndex { $0.id == "photo-30" })
        library.photos[index].deletedAt = try Date("2026-12-01T00:00:00Z", strategy: .iso8601)
        let favorites = try library.builder().drafts(today: today).draft(.favorites)
        #expect(!favorites.allIds.contains("photo-30"))
        #expect(favorites.allIds == ["photo-32", "photo-40", "photo-42", "photo-46", "photo-55", "photo-56"])
    }

    @Test("폴더를 고르면 하위 폴더의 사진까지 들어 있어야 한다")
    func folderIncludesSubfolders() throws {
        let travel = try library.builder().drafts(today: today).draft(.folder(id: "folder-travel"))
        #expect(travel.title == "여행")
        #expect(travel.allIds.contains("photo-40"))  // 여행 / 2026.10 제주 / 1일차
    }

    @Test("접은 묶음은 그리드처럼 대표 사진 한 장만 들어가야 한다")
    func collapsesStack() throws {
        let day2 = try library.builder().drafts(today: today).draft(.folder(id: "folder-jeju-day2"))
        #expect(day2.allIds.intersection(stackIds) == ["photo-46"])
    }

    @Test("대표 사진이 없는 곳에서는 묶음에서 가장 최근에 찍은 사진 한 장만 들어가야 한다")
    func collapsesStackWithoutCover() throws {
        var library = library
        let index = try #require(library.photos.firstIndex { $0.id == "photo-46" })
        library.photos[index].deletedAt = try Date("2026-12-01T00:00:00Z", strategy: .iso8601)
        let day2 = try library.builder().drafts(today: today).draft(.folder(id: "folder-jeju-day2"))
        let kept = day2.allIds.intersection(stackIds)
        let newest = library.photos.filter { stackIds.contains($0.id) && $0.id != "photo-46" }.max { $0.takenAt < $1.takenAt }
        #expect(kept == [try #require(newest).id])
    }

    @Test("펼쳐 둔 묶음은 사진이 모두 들어가야 한다")
    func keepsUnstackedGroup() throws {
        let unstacked = library.similarGroups.map { SimilarGroup(id: $0.id, stacked: false, coverPhotoId: $0.coverPhotoId) }
        let day2 = try library.builder(similarGroups: unstacked).drafts(today: today).draft(.folder(id: "folder-jeju-day2"))
        #expect(day2.allIds.isSuperset(of: stackIds))
    }

    @Test("찍은 곳의 날짜로 달과 날이 같고 해가 앞선 사진만 n년 전 오늘이어야 한다")
    func findsOnThisDay() throws {
        var library = library
        // 서울 2025-12-22 05:00. UTC로는 전날이라 기기 시간대로 계산하면 빠진다.
        try library.retake("photo-30", at: "2025-12-21T20:00:00Z")
        try library.retake("photo-32", at: "2024-12-22T03:00:00Z")
        // 올해 오늘은 n년 전이 아니다.
        try library.retake("photo-40", at: "2026-12-22T03:00:00Z")
        // 서울 2025-12-23 00:30. UTC로는 오늘과 날이 같지만 찍은 곳에서는 다음 날이다.
        try library.retake("photo-42", at: "2025-12-22T15:30:00Z")
        let favorites = try library.builder().drafts(today: today).draft(.favorites)
        #expect(favorites.onThisDay.map(\.id) == ["photo-30", "photo-32"])
        #expect(Set(favorites.picks.map(\.id)).isDisjoint(with: ["photo-30", "photo-32"]))
        #expect(favorites.picks.map(\.id).contains("photo-40"))
    }

    @Test("RAW+JPEG 묶음은 그리드처럼 RAW가 아닌 표지 한 장만 들어가야 한다")
    func foldsRawBundle() throws {
        var library = library
        let raw = try library.addRaw(to: "photo-30")
        let favorites = try library.builder().drafts(today: today).draft(.favorites)
        #expect(favorites.allIds.contains("photo-30"))
        #expect(!favorites.allIds.contains(raw))
        #expect(favorites.allIds.count == 7)
    }

    @Test("묶음의 표지가 휴지통에 가면 남은 RAW 한 장이 들어가야 한다")
    func keepsLoneRaw() throws {
        var library = library
        let raw = try library.addRaw(to: "photo-30")
        let index = try #require(library.photos.firstIndex { $0.id == "photo-30" })
        library.photos[index].deletedAt = try Date("2026-12-01T00:00:00Z", strategy: .iso8601)
        let favorites = try library.builder().drafts(today: today).draft(.favorites)
        #expect(favorites.allIds.contains(raw))
        #expect(!favorites.allIds.contains("photo-30"))
    }

    @Test("인물 탭에서 숨긴 사람은 목록을 만들지 않아야 한다")
    func leavesOutHiddenPerson() {
        let sources = library.builder(hiddenTagIds: ["tag-mom"]).drafts(today: today).map(\.source)
        #expect(!sources.contains(.tag(id: "tag-mom")))
        #expect(sources.contains(.tag(id: "tag-jimin")))
    }

    @Test("같은 날에는 같은 순서여야 하고, 하루치 24장을 넘지 않아야 한다")
    func picksAreStableForADay() throws {
        let builder = library.builder()
        let first = builder.drafts(today: today)
        #expect(first.map { $0.picks.map(\.id) } == builder.drafts(today: today).map { $0.picks.map(\.id) })
        #expect(first.allSatisfy { $0.picks.count <= WidgetFeedBuilder.picksPerFeed })
        #expect(try first.draft(.favorites).picks.count == 7)
    }
}

/// 앱을 새로 깔아도 폰에 남은 예전 목록을 위젯이 읽어야 한다. 앱을 열기 전까지는 그 목록으로 그린다.
struct WidgetFeedsCompatibilityTests {
    @Test("폴더 이름, 메모, 필름 칸이 든 예전 목록도 읽어야 한다")
    func readsOldFeeds() throws {
        let old = """
        {"day":"2026-12-22","feeds":[{"onThisDay":[],"picks":[{"day":"2025-08-14","film":"Portra 400 · 롤 07",\
        "folderName":"2026.10 제주","memo":"애월 카페","photoId":"photo-40","thumbnail":"abc.jpg"}],\
        "source":{"favorites":{}},"title":"즐겨찾기"}],"generatedAt":"2026-12-22T03:00:00Z","version":1}
        """
        let root = URL.temporaryDirectory.appending(path: "widget-old-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WidgetStore(root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: store.feedsURL)
        let feeds = try #require(try store.readFeeds())
        #expect(feeds.feed(for: .favorites)?.picks == [WidgetPhoto(photoId: "photo-40", thumbnail: "abc.jpg", day: "2025-08-14")])
        #expect(WidgetStore.wideName(of: "abc.jpg") == "abc-wide.jpg")
    }
}

/// 공유 폴더에 무엇을 쓰고 무엇을 지우는지.
struct WidgetSupplierTests {
    private let root = URL.temporaryDirectory.appending(path: "widget-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let now = try! Date("2026-12-22T03:00:00Z", strategy: .iso8601)
    private let seoul = TimeZone(identifier: "Asia/Seoul")!
    private var store: WidgetStore { WidgetStore(root: root) }

    private func supplier(
        _ repository: MockPhotoRepository? = nil, byteLimit: Int = WidgetSupplier.defaultByteLimit
    ) throws -> WidgetSupplier {
        WidgetSupplier(repository: try repository ?? MockPhotoRepository(library: .load()), store: store, byteLimit: byteLimit)
    }

    private func thumbnailNames() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: store.thumbnailsURL.path(percentEncoded: false)))
    }

    private func size(of name: String) throws -> Int {
        try #require(try store.thumbnailURL(name).resourceValues(forKeys: [.fileSizeKey]).fileSize)
    }

    /// 목록이 가리키는 정사각형과 가로 썸네일.
    private func referencedNames(_ feeds: WidgetFeeds) -> Set<String> {
        Set(feeds.feeds.flatMap { ($0.onThisDay + $0.picks).flatMap { [$0.thumbnail, WidgetStore.wideName(of: $0.thumbnail)] } })
    }

    private func pixelSize(of name: String) throws -> CGSize {
        let image = try #require(UIImage(contentsOfFile: store.thumbnailURL(name).path(percentEncoded: false)))
        return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    @Test("쓴 목록을 위젯 쪽에서 그대로 읽고, 목록의 사진마다 정사각형과 가로 썸네일이 있어야 한다")
    func writesFeedsAndThumbnails() async throws {
        let written = try await supplier().refresh(now: now, timeZone: seoul)
        let read = try #require(try store.readFeeds())
        #expect(read == written)
        #expect(read.day == "2026-12-22")
        let photos = read.feeds.flatMap { $0.onThisDay + $0.picks }
        #expect(!photos.isEmpty)
        let side = CGFloat(WidgetSupplier.thumbnailSide)
        for photo in photos {
            #expect(try pixelSize(of: photo.thumbnail) == CGSize(width: side, height: side))
            #expect(try pixelSize(of: WidgetStore.wideName(of: photo.thumbnail)) == WidgetSupplier.wideSize)
        }
        let film = try #require(photos.first { $0.photoId == "photo-40" })
        // 파일의 11월 20일이 아니라 앱에서 바꾼 날짜다.
        #expect(film.day == "2026-10-02")
    }

    @Test("목록의 날짜는 기기 시간대의 오늘이어야 한다")
    func feedDayFollowsDeviceTimeZone() async throws {
        // 서울은 12월 22일 12시, 하와이는 12월 21일 17시다.
        let hawaii = try #require(TimeZone(identifier: "Pacific/Honolulu"))
        #expect(try await supplier().refresh(now: now, timeZone: hawaii).day == "2026-12-21")
    }

    @Test("앱에서 휴지통에 넣은 사진은 다시 쓴 목록에서 빠져야 한다")
    func dropsTrashedPhoto() async throws {
        let repository = try MockPhotoRepository(library: .load())
        let supplier = try supplier(repository)
        let before = try await supplier.refresh(now: now, timeZone: seoul)
        #expect(before.feed(for: .favorites)?.picks.contains { $0.photoId == "photo-30" } == true)
        _ = try await repository.trashPhotos(["photo-30"], confirmedCount: nil, changeId: PhotoChange.newId())
        let after = try await supplier.refresh(now: now, timeZone: seoul)
        #expect(after.feeds.allSatisfy { feed in !(feed.onThisDay + feed.picks).contains { $0.photoId == "photo-30" } })
    }

    @Test("RAW+JPEG 묶음은 RAW의 썸네일을 받지 않아야 한다")
    func skipsBundledRawThumbnail() async throws {
        var library = try MockLibrary.load()
        let raw = try library.addRaw(to: "photo-30")
        let feeds = try await supplier(MockPhotoRepository(library: library)).refresh(now: now, timeZone: seoul)
        #expect(!feeds.feeds.contains { ($0.onThisDay + $0.picks).contains { $0.photoId == raw } })
        #expect(try !thumbnailNames().contains(WidgetSupplier.thumbnailName(of: raw)))
    }

    @Test("인물 탭에서 숨긴 사람의 목록은 쓰지 않아야 한다")
    func leavesOutHiddenPersonFeed() async throws {
        let repository = try MockPhotoRepository(library: .load())
        try await repository.setHidden(true, kind: .hiddenPerson, targetIds: ["tag-mom"])
        let feeds = try await supplier(repository).refresh(now: now, timeZone: seoul)
        #expect(feeds.feed(for: .tag(id: "tag-mom")) == nil)
        #expect(feeds.feed(for: .tag(id: "tag-jimin")) != nil)
    }

    @Test("새 썸네일을 받지 않을 때는 이미 쓴 썸네일의 사진만 목록에 남아야 한다")
    func reusesThumbnailsWithoutFetching() async throws {
        var offline = try supplier()
        offline.fetchesNewThumbnails = false
        let empty = try await offline.refresh(now: now, timeZone: seoul)
        #expect(empty.feeds.allSatisfy { $0.onThisDay.isEmpty && $0.picks.isEmpty })

        let full = try await supplier().refresh(now: now, timeZone: seoul)
        #expect(try await offline.refresh(now: now, timeZone: seoul) == full)
    }

    @Test("가로 썸네일이 없는 옛 썸네일은 다시 그려 둘 다 있어야 하고, 새로 받지 않을 때는 정사각형만으로 남아야 한다")
    func upgradesSquareOnlyThumbnails() async throws {
        let full = try await supplier().refresh(now: now, timeZone: seoul)
        let squares = Set(full.feeds.flatMap { ($0.onThisDay + $0.picks).map(\.thumbnail) })
        for name in squares { try FileManager.default.removeItem(at: store.thumbnailURL(WidgetStore.wideName(of: name))) }

        var offline = try supplier()
        offline.fetchesNewThumbnails = false
        #expect(try await offline.refresh(now: now, timeZone: seoul) == full)
        #expect(try thumbnailNames() == squares)

        #expect(try await supplier().refresh(now: now, timeZone: seoul) == full)
        #expect(try thumbnailNames() == referencedNames(full))
        for name in squares { #expect(try pixelSize(of: WidgetStore.wideName(of: name)) == WidgetSupplier.wideSize) }
    }

    private func failing() throws -> MockPhotoRepository {
        var trouble = MockPhotoRepository.Trouble()
        trouble.failedLargeThumbnailCount = 100_000
        return try MockPhotoRepository(library: .load(), trouble: trouble)
    }

    @Test("가로가 없는 옛 썸네일은 큰 썸네일을 받지 못해도 정사각형으로 목록에 남고, 다음에 가로를 채워야 한다")
    func keepsOldSquaresWhenFetchFails() async throws {
        let full = try await supplier().refresh(now: now, timeZone: seoul)
        let squares = Set(full.feeds.flatMap { ($0.onThisDay + $0.picks).map(\.thumbnail) })
        for name in squares { try FileManager.default.removeItem(at: store.thumbnailURL(WidgetStore.wideName(of: name))) }

        // 비행기 모드나 5xx에서 사진이 모두 빠져 위젯이 비던 자리다.
        #expect(try await supplier(failing()).refresh(now: now, timeZone: seoul) == full)
        #expect(try thumbnailNames() == squares)

        #expect(try await supplier().refresh(now: now, timeZone: seoul) == full)
        #expect(try thumbnailNames() == referencedNames(full))
    }

    @Test("가로 한 쌍이 상한을 넘으면 옛 정사각형만으로 상한 안에 남아야 한다")
    func keepsOldSquareWhenPairOverLimit() async throws {
        let full = try await supplier().refresh(now: now, timeZone: seoul)
        let squares = Set(full.feeds.flatMap { ($0.onThisDay + $0.picks).map(\.thumbnail) })
        for name in squares { try FileManager.default.removeItem(at: store.thumbnailURL(WidgetStore.wideName(of: name))) }
        let squareTotal = try squares.reduce(0) { try $0 + size(of: $1) }

        // 정사각형 합만큼이면 앞의 몇 장만 새 쌍이 들어가고, 뒤는 쌍이 넘쳐 옛 정사각형으로 남는다.
        let feeds = try await supplier(byteLimit: squareTotal).refresh(now: now, timeZone: seoul)
        let kept = feeds.feeds.flatMap { ($0.onThisDay + $0.picks).map(\.thumbnail) }
        let onDisk = try thumbnailNames()
        #expect(try referencedNames(feeds).filter(onDisk.contains).reduce(0) { try $0 + size(of: $1) } <= squareTotal)
        #expect(kept.contains { !onDisk.contains(WidgetStore.wideName(of: $0)) })
        #expect(kept.contains { onDisk.contains(WidgetStore.wideName(of: $0)) })
    }

    @Test("가로만 있고 정사각형이 없으면 둘 다 다시 그리고, 받지 못하면 그 사진만 빠져야 한다")
    func redrawsWhenOnlyWideExists() async throws {
        let full = try await supplier().refresh(now: now, timeZone: seoul)
        let squares = Set(full.feeds.flatMap { ($0.onThisDay + $0.picks).map(\.thumbnail) })
        for name in squares { try FileManager.default.removeItem(at: store.thumbnailURL(name)) }

        let failed = try await supplier(failing()).refresh(now: now, timeZone: seoul)
        #expect(failed.feeds.allSatisfy { $0.onThisDay.isEmpty && $0.picks.isEmpty })

        #expect(try await supplier().refresh(now: now, timeZone: seoul) == full)
        let side = CGFloat(WidgetSupplier.thumbnailSide)
        for name in squares { #expect(try pixelSize(of: name) == CGSize(width: side, height: side)) }
    }

    @Test("중간에 취소돼도 그때까지 쓴 썸네일은 남고, 다음 새로 고침이 이어 받아 끝내야 한다")
    func resumesAfterCancel() async throws {
        var trouble = MockPhotoRepository.Trouble()
        trouble.largeThumbnailDelay = .milliseconds(40)
        let slow = try supplier(MockPhotoRepository(library: .load(), trouble: trouble))
        let task = Task { try await slow.refresh(now: now, timeZone: seoul) }
        try await Task.sleep(for: .milliseconds(400))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let written = try thumbnailNames().filter { !$0.hasSuffix("-wide.jpg") }
        #expect(!written.isEmpty)

        // 이미 쓴 썸네일은 다시 받지 않고 쓴다.
        var offline = try supplier()
        offline.fetchesNewThumbnails = false
        let partial = try await offline.refresh(now: now, timeZone: seoul)
        #expect(Set(partial.feeds.flatMap { ($0.onThisDay + $0.picks).map(\.thumbnail) }) == written)

        let full = try await supplier().refresh(now: now, timeZone: seoul)
        #expect(full.feeds.flatMap { $0.onThisDay + $0.picks }.count > partial.feeds.flatMap { $0.onThisDay + $0.picks }.count)
        #expect(try thumbnailNames() == referencedNames(full))
    }

    @Test("썸네일을 받지 못한 사진만 빠지고 나머지는 써야 한다")
    func skipsFailedThumbnail() async throws {
        var trouble = MockPhotoRepository.Trouble()
        trouble.failedLargeThumbnailCount = 1
        let repository = try MockPhotoRepository(library: .load(), trouble: trouble)
        let feeds = try await supplier(repository).refresh(now: now, timeZone: seoul)
        // 즐겨찾기 7장 중 처음 부른 한 장만 빠진다.
        #expect(feeds.feed(for: .favorites)?.picks.count == 6)
    }

    @Test("상한을 넘으면 목록이 가리키는 썸네일이 상한 안이고, 앞에 놓인 곳부터 사진이 남아야 한다")
    func staysUnderLimit() async throws {
        let full = try await supplier().refresh(now: now, timeZone: seoul)
        let fullNames = referencedNames(full)
        let fullTotal = try fullNames.reduce(0) { try $0 + size(of: $1) }
        try FileManager.default.removeItem(at: root)

        let limit = fullTotal / 3
        let feeds = try await supplier(byteLimit: limit).refresh(now: now, timeZone: seoul)
        let names = referencedNames(feeds)
        #expect(try names.reduce(0) { try $0 + size(of: $1) } <= limit)
        #expect(names.count < fullNames.count)
        #expect(try thumbnailNames() == names)
        #expect(feeds.feed(for: .favorites)?.picks.isEmpty == false)
        #expect(feeds.feed(for: .folder(id: "folder-inbox"))?.picks.isEmpty == false)
    }

    @Test("상한을 넘으면 목록에 없는 썸네일을 오래 안 쓴 것부터 지우고, 다른 파일은 건드리지 않아야 한다")
    func removesOldThumbnailsOnly() async throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: store.thumbnailsURL, withIntermediateDirectories: true)
        let filler = Data(repeating: 0, count: 100_000)
        for (name, day) in [("old.jpg", "2026-01-01"), ("older.jpg", "2025-01-01"), ("recent.jpg", "2026-12-21")] {
            let url = store.thumbnailURL(name)
            try filler.write(to: url)
            try fileManager.setAttributes(
                [.modificationDate: try Date("\(day)T00:00:00Z", strategy: .iso8601)],
                ofItemAtPath: url.path(percentEncoded: false)
            )
        }
        try filler.write(to: store.thumbnailURL("note.txt"))
        let outside = root.appending(path: "outside.jpg")
        try filler.write(to: outside)

        let full = try await supplier().refresh(now: now, timeZone: seoul)
        let names = referencedNames(full)
        #expect(try thumbnailNames() == names.union(["old.jpg", "older.jpg", "recent.jpg", "note.txt"]))
        let referenced = try names.reduce(0) { try $0 + size(of: $1) }
        // 오래된 두 개를 지워야 상한 안에 들어간다.
        let feeds = try await supplier(byteLimit: referenced + 150_000).refresh(now: now, timeZone: seoul)
        #expect(feeds == full)
        #expect(try thumbnailNames() == names.union(["recent.jpg", "note.txt"]))
        #expect(fileManager.fileExists(atPath: outside.path(percentEncoded: false)))
    }
}
