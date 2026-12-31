import Foundation
import Testing
@testable import Chaenpics

/// RAW와 JPEG 묶음에서 한 장만 휴지통으로 보내는 동안(`BatchSender`), 그리드가 남은 한 장만 보이는지.
/// 사진 화면의 "이것만 삭제"는 묶음의 한 장만 보낸다.
@MainActor
struct PendingTrashBundleTests {
    private let library: MockLibrary
    private let day: Date

    init() throws {
        var library = try MockLibrary.load()
        let index = try #require(library.photos.firstIndex { $0.id == "photo-30" })
        let jpeg = try library.photos[index].changing(id: "photo-30", ["bundleId": "bundle-30"])
        let raw = try jpeg.changing(id: "photo-30-raw", ["mime": "image/x-adobe-dng", "fileName": "photo-30-raw.DNG"])
        library.photos[index] = jpeg
        library.photos.insert(raw, at: index)
        self.library = library
        day = try gmtDay("2026-10-04")
    }

    private func pair(_ sections: [PhotoGridSection]) -> [[Photo.ID]] {
        sections.flatMap(\.cells).filter { $0.photo.bundleId == "bundle-30" }.map { $0.photos.map(\.id) }
    }

    private func photoCount(_ sections: [PhotoGridSection]) -> Int { sections.flatMap(\.cells).reduce(0) { $0 + $1.photos.count } }

    /// 한 장씩 빼 보며 남은 한 장만 칸과 장 수, 모두 고른 대상에 있는지 본다.
    private func expectsOneLeft(_ sections: (Set<Photo.ID>) -> [PhotoGridSection]) {
        let all = sections([])
        #expect(pair(all) == [["photo-30", "photo-30-raw"]])
        for (hidden, left) in [("photo-30-raw", "photo-30"), ("photo-30", "photo-30-raw")] {
            let shown = sections([hidden])
            #expect(pair(shown) == [[left]], "\(hidden)를 보내는 동안")
            #expect(photoCount(shown) == photoCount(all) - 1)
            var selection = PhotoSelection()
            let cells = shown.flatMap(\.cells)
            selection.selectAll(cells)
            let picked = selection.selected(in: cells).photos.map(\.id)
            #expect(picked.contains(left) && !picked.contains(hidden))
        }
    }

    @Test("날짜별의 그리드(주, 월, 연)와 달력에서 묶음의 한 장만 보내는 동안, 남은 한 장만 칸과 장 수, 고른 대상에 있어야 한다")
    func daysGrid() {
        let days = PhotoDays(photos: library.photos, memos: [])
        for unit in [DayPeriod.Unit.week, .month, .year] {
            expectsOneLeft { days.sections(in: DayPeriod(unit, containing: day), hiding: $0) }
        }
        expectsOneLeft { [PhotoGridSection(id: "day", cells: PhotoGridCell.cells(days.day(day).hiding($0).photos))] }
    }

    @Test("날짜별과 검색에서 보내는 것이 없으면, 빼기 전과 같은 그리드여야 한다")
    func nothingHidden() {
        let days = PhotoDays(photos: library.photos, memos: [])
        let period = DayPeriod(.year, containing: day)
        #expect(days.sections(in: period, hiding: []) == days.sections(in: period))
        let result = SearchResult(words: [], hasFilters: true, photos: library.photos, memos: [], relaxations: [])
        #expect(result.sections(hiding: []) == result.sections)
    }

    @Test("검색 결과에서 묶음의 한 장만 보내는 동안, 남은 한 장만 칸과 장 수, 고른 대상에 있어야 한다")
    func searchGrid() {
        let result = SearchResult(words: [], hasFilters: true, photos: library.photos, memos: [], relaxations: [])
        expectsOneLeft { result.sections(hiding: $0) }
        expectsOneLeft { result.sections(onlyIn: ["photo-30", "photo-30-raw"], hiding: $0) }
    }

    /// 폴더는 고치기 전에도 사진 단위로 빼고 있었다(`FolderDetail.hiding`). 같은 동작을 지키는 시험이다.
    @Test("폴더에서 묶음의 한 장만 보내는 동안, 남은 한 장만 칸과 장 수, 고른 대상에 있어야 한다")
    func folderGrid() async throws {
        let repository = MockPhotoRepository(library: library)
        let model = FolderDetailModel(folderId: "folder-jeju", repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let detail = try #require(model.loader.value)
        expectsOneLeft { detail.hiding($0).grid(filter: .init(), expandedStackIds: []).sections }
    }
}
