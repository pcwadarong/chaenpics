import Foundation
import Testing
@testable import Chaenpics

struct FolderHomeTests {
    private let library: MockLibrary

    init() throws {
        library = try .load()
    }

    private func home(_ library: MockLibrary) throws -> FolderHome {
        try FolderHome(
            folders: library.folders,
            photos: library.photos.filter { $0.deletedAt == nil },
            memos: library.memos,
            inboxId: "folder-inbox"
        )
    }

    @Test("목데이터로 홈을 만들었을 때, 위쪽 숫자는 목데이터를 센 값과 같아야 한다")
    func summaryMatchesLibrary() throws {
        let home = try home(library)

        #expect(home.folderCount == 7)
        #expect(home.photoCount == 60)
        #expect(home.totalBytes == 1_596_663_710)
        #expect(home.inboxPhotoCount == 10)
        #expect(home.memoPhotoCount == 3)
        #expect(home.dayMemoCount == 1)
        #expect(home.favoriteCount == 7)
    }

    @Test("목데이터로 홈을 만들었을 때, 카드는 받은 편지함을 뺀 맨 위 폴더이고 하위 폴더의 사진까지 세어야 한다")
    func cardsIncludeSubfolders() throws {
        let cards = try home(library).cards
        let summary = cards.map { "\($0.folder.name) \($0.subfolderCount) \($0.photoCount)" }

        #expect(summary.sorted() == ["간직 0 6", "블로그 대기 0 9", "아카이브 0 8", "여행 3 27"].sorted())
    }

    @Test("최근 수정순일 때, 하위 폴더만 바뀐 폴더도 그 시각으로 앞에 와야 한다")
    func recentSortIncludesSubfolders() throws {
        let cards = try home(library).cards.sorted(by: .recent)

        #expect(cards.map(\.folder.name) == ["여행", "간직", "블로그 대기", "아카이브"])
    }

    @Test("이름순일 때, 숫자는 글자가 아니라 크기로 비교해야 한다")
    func nameSortIsNumeric() throws {
        let cards = ["폴더 10", "폴더 2", "간직"].map { name in
            FolderCard(
                folder: Folder(
                    id: name, parentId: nil, name: name, sortOrder: 0,
                    coverPhotoId: nil, offlinePinned: false, updatedAt: .now
                ),
                subfolderCount: 0, updatedAt: .now, photos: []
            )
        }

        #expect(cards.sorted(by: .name).map(\.folder.name) == ["간직", "폴더 2", "폴더 10"])
    }

    @Test("수정 시각이나 이름이 같을 때, 들어온 순서와 상관없이 늘 같은 순서여야 한다", arguments: [
        (FolderSort.recent, ["c", "b", "a"]), (.name, ["a", "b", "c"]),
    ])
    func sortTiesAreStable(sort: FolderSort, expected: [String]) {
        let cards = ["b", "c", "a"].map { id in
            FolderCard(
                folder: Folder(
                    id: id, parentId: nil, name: "같은 이름", sortOrder: 0,
                    coverPhotoId: nil, offlinePinned: false, updatedAt: .distantPast
                ),
                subfolderCount: 0, updatedAt: .distantPast, photos: []
            )
        }

        #expect(cards.sorted(by: sort).map(\.id) == expected)
        #expect(cards.reversed().sorted(by: sort).map(\.id) == expected)
    }

    @Test("찍은 시각이 같을 때, 대표 사진과 즐겨찾기는 들어온 순서와 상관없이 늘 같은 순서여야 한다")
    func photoTiesAreStable() throws {
        let folder = try #require(library.folders.first { $0.id == "folder-jeju" })
        let takenAt = Date.now.timeIntervalSinceReferenceDate
        let sameTime = try library.photos.filter { $0.folderId == folder.id }.map { photo in
            var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(photo)) as? [String: Any])
            json["takenAtOverride"] = takenAt
            json["favorite"] = true
            return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: json))
        }
        func covers(_ photos: [Photo]) -> [Photo.ID] {
            FolderCard(folder: folder, subfolderCount: 0, updatedAt: .now, photos: photos).coverPhotoIds
        }

        #expect(covers(sameTime) == covers(sameTime.reversed()))
        #expect(sameTime.favoritesByNewest == sameTime.reversed().favoritesByNewest)
        #expect(sameTime.favoritesByNewest.count == 4)
    }

    @Test("폴더에 정해 둔 대표 사진이 있을 때, 그 사진이 맨 앞에 오고 나머지는 최근에 찍은 순서여야 한다")
    func coverPhotoComesFirst() throws {
        let card = try #require(try home(library).cards.first { $0.id == "folder-keep" })

        #expect(card.coverPhotoIds == ["photo-56", "photo-55", "photo-57"])
    }

    @Test("대표 사진이 휴지통에 있을 때, 모자이크와 모든 장 수에서 빠져야 한다")
    func trashedPhotoDisappears() throws {
        var library = library
        for id in ["photo-56", "photo-40"] {
            let index = try #require(library.photos.firstIndex { $0.id == id })
            library.photos[index].deletedAt = .now
        }
        let home = try home(library)
        let card = try #require(home.cards.first { $0.id == "folder-keep" })

        #expect(card.coverPhotoIds == ["photo-55", "photo-57", "photo-58"])
        #expect(home.photoCount == 58)
        #expect(home.favoriteCount == 5)
        #expect(home.memoPhotoCount == 2)
    }

    @Test("만든 폴더가 이미 목록에 있을 때, 다시 넣어도 카드와 폴더 수가 늘지 않아야 한다")
    func addingExistingFolderDoesNothing() throws {
        var home = try home(library)
        let folder = Folder(
            id: "folder-new", parentId: nil, name: "전시", sortOrder: 5,
            coverPhotoId: nil, offlinePinned: false, updatedAt: .now
        )
        home.addTopLevelFolder(folder)
        home.addTopLevelFolder(folder)

        #expect(home.cards.count == 5)
        #expect(home.folderCount == 8)
    }

    @Test("받은 편지함을 찾지 못했을 때, 0장으로 보이지 않고 에러로 알려야 한다")
    func missingInboxThrows() {
        #expect(throws: PhotoRepositoryError.folderNotFound("folder-none")) {
            try FolderHome(folders: library.folders, photos: [], memos: [], inboxId: "folder-none")
        }
    }

    @Test("메모를 모았을 때, 휴지통 사진의 메모를 빼고 사진과 하루의 메모가 최근에 쓴 순서로 나와야 한다")
    func memosAreNewestFirst() throws {
        let all = MemoCollection(photos: library.photos, memos: library.memos)
        #expect(all.entries.map(\.id) == ["memo-2", "memo-1", "memo-4", "memo-3"])
        #expect(all.photoIds == ["photo-21", "photo-40", "photo-55"])
        #expect(all.countText == "3장 · 하루 1개")
        let day = try #require(all.entries.first { $0.day != nil })
        #expect(day.caption == "그날 메모 · 2026.10.02")
        #expect(day.photo?.id == PhotoDays(photos: library.photos, memos: []).day(try gmtDay("2026-10-02")).cover?.id)

        let trashed = MemoCollection(photos: library.photos.filter { $0.id != "photo-40" }, memos: library.memos)
        #expect(trashed.entries.map(\.id) == ["memo-2", "memo-4", "memo-3"])
        // 사진이 없는 날의 메모도 남는다.
        let noPhotos = MemoCollection(photos: [], memos: library.memos)
        #expect(noPhotos.entries.map(\.id) == ["memo-4"] && noPhotos.entries[0].photo == nil && noPhotos.photoIds.isEmpty)
    }

    @Test("즐겨찾기를 모았을 때, 바꾼 날짜까지 반영해 최근에 찍은 순서로 나와야 한다")
    func favoritesAreNewestFirst() {
        let favorites = library.photos.favoritesByNewest

        #expect(favorites.count == 7)
        #expect(favorites.allSatisfy { $0.favorite })
        #expect(favorites.map(\.takenAt) == favorites.map(\.takenAt).sorted(by: >))
        #expect(favorites.first?.id == "photo-30")
    }

    @Test("장소 이름이 없을 때, 사진 옆 글에는 찍은 곳 기준의 날짜만 나와야 한다")
    func dayAndPlace() throws {
        let named = try #require(library.photos.first { $0.id == "photo-40" })
        let unnamed = try #require(library.photos.first { $0.id == "photo-02" })

        #expect(named.dayAndPlace == "2026.10.02 · 애월")
        #expect(unnamed.dayAndPlace == "2026.12.18")
    }
}
