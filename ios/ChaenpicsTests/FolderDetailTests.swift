import Foundation
import Testing
@testable import Chaenpics

struct FolderDetailTests {
    private let library: MockLibrary

    init() throws {
        library = try .load()
    }

    private func detail(
        _ folderId: Folder.ID,
        photos: [Photo]? = nil,
        photoTags: [PhotoTag]? = nil,
        groups: [SimilarGroup]? = nil,
        members: [SimilarMember]? = nil
    ) throws -> FolderDetail {
        try FolderDetail(
            folderId: folderId,
            folders: library.folders,
            photos: photos ?? library.photos,
            tags: library.tags,
            photoTags: photoTags ?? library.photoTags,
            similarGroups: groups ?? library.similarGroups,
            similarMembers: members ?? library.similarMembers,
            inboxId: "folder-inbox"
        )
    }

    /// 목데이터의 사진에서 정한 값만 바꾼다.
    private func photo(_ id: Photo.ID, _ changes: [String: Any]) throws -> Photo {
        let photo = try #require(library.photos.first { $0.id == id })
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(photo)) as? [String: Any])
        json.merge(changes) { $1 }
        return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func replacing(_ changed: [Photo]) -> [Photo] {
        library.photos.map { photo in changed.first { $0.id == photo.id } ?? photo }
    }

    // MARK: - 폴더

    @Test("하위 폴더가 있을 때, 바로 아래 폴더만 정해 둔 순서로 나오고 장 수와 용량은 하위 폴더까지 합쳐야 한다")
    func summaryIncludesSubfolders() throws {
        let travel = try detail("folder-travel")
        let jeju = try detail("folder-jeju")

        #expect(travel.subfolders.map { "\($0.folder.name) \($0.photoCount)" } == ["2026.10 제주 27"])
        #expect(travel.subfolderCount == 3)
        #expect(travel.photoCount == 27)
        #expect(jeju.subfolders.map { "\($0.folder.name) \($0.photoCount)" } == ["1일차 12", "2일차 11"])
        #expect(jeju.meta.hasPrefix("폴더 2 · 27장 · "))
        #expect(jeju.totalBytes == library.photos.filter { $0.folderId.hasPrefix("folder-jeju") }.reduce(0) { $0 + $1.bytes })
        #expect(try detail("folder-keep").meta.hasPrefix("6장 · "))
    }

    @Test("받은 편지함일 때만, 하위 폴더를 만들 수 없어야 한다")
    func inboxHasNoSubfolders() throws {
        #expect(try !detail("folder-inbox").allowsSubfolders)
        #expect(try detail("folder-keep").allowsSubfolders)
    }

    @Test("없는 폴더일 때, 빈 폴더로 보이지 않고 에러로 알려야 한다")
    func missingFolderThrows() {
        #expect(throws: PhotoRepositoryError.folderNotFound("folder-none")) { try detail("folder-none") }
    }

    @Test("만든 하위 폴더가 이미 목록에 있을 때, 다시 넣어도 카드와 폴더 수가 늘지 않아야 한다")
    func addingExistingSubfolderDoesNothing() throws {
        var jeju = try detail("folder-jeju")
        let folder = Folder(
            id: "folder-new", parentId: "folder-jeju", name: "3일차", sortOrder: 2,
            coverPhotoId: nil, offlinePinned: false, updatedAt: .now
        )
        jeju.addFolder(folder)
        jeju.addFolder(folder)

        #expect(jeju.subfolders.map(\.folder.name) == ["1일차", "2일차", "3일차"])
        #expect(jeju.subfolderCount == 3)
    }

    // MARK: - 사진 범위

    @Test("칩을 고르지 않았을 때는 바로 든 사진만, 하나라도 고르면 하위 폴더의 사진까지 나와야 한다")
    func filterSearchesSubfolders() throws {
        let jeju = try detail("folder-jeju")

        #expect(jeju.photoIds() == ["photo-31", "photo-30", "photo-29", "photo-28"])
        #expect(Set(jeju.photoIds(.init(favoritesOnly: true))) == ["photo-30", "photo-32", "photo-40", "photo-42", "photo-46"])
        #expect(Set(jeju.photoIds(.init(tagIds: ["tag-mom", "tag-kongi"]))) == ["photo-30", "photo-34", "photo-40"])
        #expect(try detail("folder-travel").photoIds().isEmpty)
        #expect(try detail("folder-travel").count(.init(tagIds: ["tag-mom", "tag-kongi"])) == 3)
    }

    @Test("그리드의 장 수가 제목 아래 장 수와 다를 때, 무엇을 센 값인지 함께 적어야 한다")
    func countTextExplainsScope() throws {
        let jeju = try detail("folder-jeju")
        let dayOne = try detail("folder-jeju-day1")
        let people = PhotoFilter(tagIds: ["tag-mom", "tag-kongi"])

        #expect(jeju.countText(filter: .init(), photoCount: 4) == "이 폴더에 바로 든 사진 · 4장")
        #expect(jeju.countText(filter: people, photoCount: 1_234) == "콩이 + 엄마가 함께 나온 사진 · 1,234장 · 하위 폴더 포함")
        #expect(dayOne.countText(filter: .init(), photoCount: 12) == nil)
        #expect(dayOne.countText(filter: people, photoCount: 2) == "콩이 + 엄마가 함께 나온 사진 · 2장")
        #expect(try detail("folder-travel").countText(filter: .init(), photoCount: 0) == nil)
    }

    // MARK: - 필터

    @Test("태그를 여러 개 고르고 즐겨찾기까지 골랐을 때, 모두 맞는 사진만 남아야 한다")
    func filtersIntersect() throws {
        let dayOne = try detail("folder-jeju-day1")

        #expect(dayOne.count(.init(tagIds: ["tag-kongi"])) == 5)
        #expect(dayOne.photoIds(.init(tagIds: ["tag-kongi", "tag-sea"])) == ["photo-38", "photo-34", "photo-32"])
        #expect(dayOne.photoIds(.init(favoritesOnly: true, tagIds: ["tag-kongi", "tag-sea"])) == ["photo-32"])
        #expect(dayOne.photoIds(.init(tagIds: ["tag-food", "tag-sea"])).isEmpty)
    }

    @Test("칩은 하위 폴더까지 붙은 태그만, 사람과 반려동물이 먼저이고 많이 붙은 순서로 나와야 한다")
    func chipsFollowUsage() throws {
        #expect(try detail("folder-jeju").tags.map(\.name).prefix(3) == ["콩이", "엄마", "바다"])
        #expect(try detail("folder-blog").tags.map(\.name) == ["지민", "음식", "카페", "거리", "전시", "다시 찍기"])
        #expect(try detail("folder-archive").tags.isEmpty)
    }

    @Test("고른 태그가 다시 읽은 뒤 칩에서 사라졌을 때, 그 태그로는 거르지 않아야 한다")
    func removedTagStopsFiltering() throws {
        let filter = PhotoFilter(tagIds: ["tag-mom", "tag-birthday"])

        #expect(try filter.limited(to: detail("folder-jeju-day1").tags) == PhotoFilter(tagIds: ["tag-mom"]))
    }

    @Test("거른 조건을 풀어 쓸 때, 사람만 둘 이상이면 함께 나왔다고 쓰고 받침에 맞는 조사를 붙여야 한다")
    func summaryText() throws {
        let jeju = try detail("folder-jeju")
        let blog = try detail("folder-blog")

        #expect(jeju.summary(of: .init(tagIds: ["tag-mom", "tag-kongi"])) == "콩이 + 엄마가 함께 나온 사진")
        #expect(jeju.summary(of: .init(tagIds: ["tag-kongi"])) == "콩이 사진")
        #expect(jeju.summary(of: .init(tagIds: ["tag-sea", "tag-kongi"])) == "콩이 + 바다 사진")
        #expect(jeju.summary(of: .init(favoritesOnly: true, tagIds: ["tag-mom", "tag-kongi"])) == "즐겨찾기 + 콩이 + 엄마 사진")
        #expect(blog.summary(of: .init(tagIds: ["tag-jimin"])) == "지민 사진")

        let withJimin = try detail("folder-jeju", photoTags: library.photoTags + [PhotoTag(photoId: "photo-30", tagId: "tag-jimin")])
        #expect(withJimin.summary(of: .init(tagIds: ["tag-mom", "tag-jimin"])) == "엄마 + 지민이 함께 나온 사진")
    }

    // MARK: - 날짜와 장소

    @Test("하루에 장소가 여러 곳이고 이름 없는 사진이 섞였을 때, 머리글은 하나이고 장소를 찍은 순서로 한 번씩 적어야 한다")
    func placesInShootingOrder() throws {
        let sections = try detail("folder-jeju-day1").grid(filter: .init(), expandedStackIds: []).sections

        #expect(sections.map(\.header) == [.init(day: "2026.10.02 금", places: "애월 · 협재")])
        #expect(sections.first?.cells.count == 12)

        // 사진은 최근 것부터 놓이지만 장소는 먼저 간 곳부터 적는다.
        let jeju = try detail("folder-jeju").grid(filter: .init(), expandedStackIds: []).sections
        #expect(jeju.last?.header == .init(day: "2026.10.01 목", places: "서울 · 애월"))
    }

    @Test("태그로 걸렀을 때, 머리글에는 남은 사진의 장소만 적어야 한다")
    func placesFollowFilter() throws {
        let sections = try detail("folder-jeju-day1").grid(filter: .init(tagIds: ["tag-sky"]), expandedStackIds: []).sections

        #expect(sections.map(\.header?.places) == ["협재"])
    }

    @Test("그날 사진에 모두 장소 이름이 없을 때, 머리글에는 날짜만 있어야 한다")
    func dayWithoutPlaces() throws {
        let section = try #require(detail("folder-inbox").grid(filter: .init(), expandedStackIds: []).sections.first { $0.id == "2026-12-15" })

        #expect(section.header == .init(day: "2026.12.15 화", places: ""))
    }

    @Test("자정 무렵이나 다른 나라에서 찍었을 때, 기기가 아니라 찍은 곳의 날짜로 묶고 최근 날짜부터 나와야 한다")
    func groupsByLocalDay() throws {
        let inbox = try detail("folder-inbox").grid(filter: .init(), expandedStackIds: []).sections
        #expect(inbox.map(\.id) == ["2026-12-18", "2026-12-17", "2026-12-16", "2026-12-15", "2026-12-14", "2026-12-13", "2026-12-12"])
        #expect(inbox.first { $0.id == "2026-12-14" }?.cells.map(\.id) == ["photo-06", "photo-07"])

        // 파리에서 22:15에 찍은 사진은 서울로는 다음 날이다.
        let keep = try detail("folder-keep").grid(filter: .init(), expandedStackIds: []).sections
        #expect(keep.contains { $0.id == "2026-05-14" && $0.cells.map(\.id) == ["photo-57"] })
    }

    @Test("시차가 다른 곳의 사진이 섞였을 때, 같은 날짜의 머리글이 두 번 나오지 않아야 한다")
    func mixedOffsetsKeepOneHeaderPerDay() throws {
        // 찍은 시각의 순서는 01, 02, 03이지만 02만 찍은 곳의 날짜가 다음 날이다.
        func at(_ iso: String) throws -> Double {
            try Date(iso, strategy: .iso8601).timeIntervalSinceReferenceDate
        }
        let photos = try [
            photo("photo-55", ["takenAtOriginal": at("2026-09-12T14:00:00Z"), "tzOffset": 0]),
            photo("photo-56", ["takenAtOriginal": at("2026-09-12T15:00:00Z"), "tzOffset": 540]),
            photo("photo-57", ["takenAtOriginal": at("2026-09-12T16:00:00Z"), "tzOffset": 0]),
        ]
        let sections = try detail("folder-keep", photos: photos).grid(filter: .init(), expandedStackIds: []).sections

        #expect(sections.map(\.id) == ["2026-09-13", "2026-09-12"])
        #expect(sections.map { $0.cells.map(\.id) } == [["photo-56"], ["photo-57", "photo-55"]])
    }

    // MARK: - 묶음

    @Test("묶음이 있을 때, 대표 사진 한 칸에 장 수가 보이고 펼치면 모두 나와야 한다")
    func stackCollapsesAndExpands() throws {
        let dayTwo = try detail("folder-jeju-day2")
        let collapsed = dayTwo.grid(filter: .init(), expandedStackIds: [])
        let expanded = dayTwo.grid(filter: .init(), expandedStackIds: ["group-1"])
        let stackIds: Set = ["photo-45", "photo-46", "photo-47", "photo-48", "photo-49"]

        #expect(collapsed.photoCount == 11)
        #expect(collapsed.cells.count == 7)
        let stack = collapsed.cells.filter { stackIds.contains($0.id) }
        #expect(stack.map(\.id) == ["photo-46"])
        #expect(stack.first?.photos.map(\.id) == ["photo-49", "photo-48", "photo-47", "photo-46", "photo-45"])
        #expect(expanded.photoCount == 11)
        #expect(expanded.cells.count == 11)
        #expect(expanded.cells.filter { $0.stack != nil }.map(\.id) == ["photo-49"])
        // 묶음이 있던 칸에서부터 펼쳐져, 앞의 칸은 움직이지 않는다.
        let index = try #require(collapsed.cells.firstIndex { $0.id == "photo-46" })
        #expect(expanded.cells[index].id == "photo-49")
        #expect(expanded.cells[..<index].map(\.id) == collapsed.cells[..<index].map(\.id))
    }

    @Test("필터와 묶음이 겹쳤을 때, 묶음에는 남은 사진만 세고 칸의 장 수를 더하면 위에 적은 장 수와 같아야 한다", arguments: [
        PhotoFilter(), .init(tagIds: ["tag-sea"]), .init(tagIds: ["tag-mom"]), .init(favoritesOnly: true),
        .init(favoritesOnly: true, tagIds: ["tag-sea"]),
    ])
    func stackCountsMatchFilter(filter: PhotoFilter) throws {
        // 대표 사진 46과 45에는 엄마가 없다.
        let photoTags = library.photoTags + ["photo-47", "photo-48", "photo-49"].map { PhotoTag(photoId: $0, tagId: "tag-mom") }
        let dayTwo = try detail("folder-jeju-day2", photoTags: photoTags)
        let expected = dayTwo.items.filter(filter.matches).count

        for expandedStackIds in [[], ["group-1"]] as [Set<SimilarGroup.ID>] {
            let grid = dayTwo.grid(filter: filter, expandedStackIds: expandedStackIds)
            let shownCount = grid.cells.reduce(0) { sum, cell in
                if case .collapsed(_, let photos) = cell.stack { sum + photos.count } else { sum + 1 }
            }
            #expect(grid.photoCount == expected)
            #expect(shownCount == expected)
        }
    }

    @Test("대표 사진이 걸러졌을 때는 남은 사진이 대표가 되고, 한 장만 남으면 묶음으로 보이지 않아야 한다")
    func filteredStackCover() throws {
        let withoutCover = library.photoTags + ["photo-47", "photo-48"].map { PhotoTag(photoId: $0, tagId: "tag-mom") }
        let cells = try detail("folder-jeju-day2", photoTags: withoutCover).grid(filter: .init(tagIds: ["tag-mom"]), expandedStackIds: []).cells
        #expect(cells.first { $0.stack != nil }?.id == "photo-48")
        #expect(cells.first { $0.stack != nil }?.photos.map(\.id) == ["photo-48", "photo-47"])

        let favorites = try detail("folder-jeju-day2").grid(filter: .init(favoritesOnly: true), expandedStackIds: []).cells
        #expect(favorites.map(\.id) == ["photo-46"])
        #expect(favorites.allSatisfy { $0.stack == nil })
    }

    @Test("연사 묶음이 자정을 넘겼을 때, 접은 묶음은 보이는 대표 사진의 날짜 아래에 있어야 한다")
    func stackFollowsCoverDay() throws {
        func at(_ iso: String) throws -> Double {
            try Date(iso, strategy: .iso8601).timeIntervalSinceReferenceDate
        }
        // 한국 시각으로 45, 46(대표)은 10월 3일 23시 59분, 47부터는 10월 4일이다.
        let photos = try replacing([
            photo("photo-45", ["takenAtOriginal": at("2026-10-03T14:59:57Z")]),
            photo("photo-46", ["takenAtOriginal": at("2026-10-03T14:59:58Z")]),
            photo("photo-47", ["takenAtOriginal": at("2026-10-03T15:00:01Z")]),
            photo("photo-48", ["takenAtOriginal": at("2026-10-03T15:00:02Z")]),
            photo("photo-49", ["takenAtOriginal": at("2026-10-03T15:00:03Z")]),
        ])
        func stacks(_ detail: FolderDetail, _ filter: PhotoFilter, expanded: Set<SimilarGroup.ID> = []) -> [String] {
            detail.grid(filter: filter, expandedStackIds: expanded).sections.flatMap { section in
                section.cells.filter { $0.stack != nil }.map { "\(section.id) \($0.id)" }
            }
        }
        let dayTwo = try detail("folder-jeju-day2", photos: photos)
        #expect(stacks(dayTwo, .init()) == ["2026-10-03 photo-46"])
        #expect(stacks(dayTwo, .init(), expanded: ["group-1"]) == ["2026-10-03 photo-46"])
        #expect(dayTwo.grid(filter: .init(), expandedStackIds: []).sections.map(\.id) == ["2026-10-03"])

        // 대표 사진이 걸러지면 바뀐 대표의 날짜를 따른다.
        let photoTags = library.photoTags + ["photo-45", "photo-47"].map { PhotoTag(photoId: $0, tagId: "tag-mom") }
        let withoutCover = try detail("folder-jeju-day2", photos: photos, photoTags: photoTags)
        #expect(stacks(withoutCover, .init(tagIds: ["tag-mom"])) == ["2026-10-04 photo-47"])

        // 대표를 다음 날 사진으로 바꾸면 접은 묶음도 그 날짜의 머리글 아래로 옮겨 간다.
        var changed = dayTwo
        let group = try #require(library.similarGroups.first { $0.id == "group-1" })
        changed.apply([.change(SimilarChange(
            id: "change-1", edit: .cover("group-1", "photo-48"),
            groups: [SimilarGroup(id: group.id, stacked: true, coverPhotoId: "photo-48", origin: .manual)],
            members: library.similarMembers.filter { $0.groupId == "group-1" }, removedGroupIds: []
        ))])
        #expect(stacks(changed, .init()) == ["2026-10-04 photo-48"])
        #expect(changed.grid(filter: .init(), expandedStackIds: []).sections.map(\.id) == ["2026-10-04", "2026-10-03"])
    }

    @Test("묶음을 풀었거나 사진 한 장이 묶음 두 개에 들어 있을 때도, 사진은 빠지거나 겹치지 않아야 한다")
    func unusualGroups() throws {
        let unstacked = [SimilarGroup(id: "group-1", stacked: false, coverPhotoId: "photo-46")]
        let unstackedGrid = try detail("folder-jeju-day2", groups: unstacked).grid(filter: .init(), expandedStackIds: [])
        #expect(unstackedGrid.cells.count == 11)
        #expect(unstackedGrid.cells.allSatisfy { $0.stack == nil })

        let groups = library.similarGroups + [SimilarGroup(id: "group-2", stacked: true, coverPhotoId: "photo-50")]
        let members = library.similarMembers + ["photo-49", "photo-50", "photo-51"].map {
            SimilarMember(groupId: "group-2", photoId: $0, distance: 0, keep: false)
        }
        let grid = try detail("folder-jeju-day2", groups: groups, members: members)
            .grid(filter: .init(), expandedStackIds: ["group-1", "group-2"])
        #expect(grid.cells.count == 11)
        #expect(Set(grid.cells.map(\.id)).count == 11)
    }
}

struct DurationTextTests {
    @Test("동영상 길이를 쓸 때, 한 시간이 넘을 때만 시간이 나와야 한다", arguments: [
        (0, "0:00"), (21_000, "0:21"), (754_000, "12:34"), (3_723_000, "1:02:03"),
    ])
    func clock(milliseconds: Int, text: String) {
        #expect(Duration.milliseconds(milliseconds).clockText == text)
    }
}

private extension FolderDetail {
    /// 묶음을 펼쳤을 때 보이는 사진.
    func photoIds(_ filter: PhotoFilter = .init()) -> [Photo.ID] {
        grid(filter: filter, expandedStackIds: ["group-1"]).cells.map(\.id)
    }

    func count(_ filter: PhotoFilter) -> Int {
        grid(filter: filter, expandedStackIds: []).photoCount
    }
}
