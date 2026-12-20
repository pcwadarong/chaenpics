import Foundation
import Testing
@testable import Chaenpics

/// 사진이 어느 날짜에 나오는지와 연, 월, 주의 경계.
struct PhotoDaysTests {
    private let library: MockLibrary

    init() throws {
        library = try .load()
    }

    private func ids(on day: String, in days: PhotoDays) throws -> [Photo.ID] {
        days.day(try gmtDay(day)).photos.map(\.id)
    }

    /// 원본 시각, 바꾼 시각, 시차만 정한 사진.
    private func photo(_ id: String, _ original: String, override: String? = nil, offset: Int) throws -> Photo {
        let base = try #require(library.photos.first)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any])
        let seconds = { (text: String) in try Date(text, strategy: .iso8601).timeIntervalSinceReferenceDate }
        json["id"] = id
        json["takenAtOriginal"] = try seconds(original)
        json["takenAtOverride"] = try override.map(seconds)
        json["tzOffset"] = offset
        return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: json))
    }

    // MARK: - 날짜

    @Test("날짜를 바꾼 사진일 때, 바꾼 날에만 나오고 파일 날짜에는 나오지 않아야 한다")
    func overriddenPhotoMovesOnce() throws {
        let days = PhotoDays(photos: library.photos, memos: library.memos)

        #expect(try ids(on: "2026-10-02", in: days).contains("photo-40"))
        #expect(try !ids(on: "2026-11-20", in: days).contains("photo-40"))
        #expect(days.days.flatMap(\.photos).map(\.id).sorted() == library.photos.map(\.id).sorted())
    }

    @Test("다른 화면에서 날짜를 바꾸거나 되돌렸을 때, 다시 읽지 않아도 그 날로 옮겨가야 한다")
    func appliesSavedDate() throws {
        var days = PhotoDays(photos: library.photos, memos: library.memos)
        let moved = try #require(library.photos.first { $0.id == "photo-01" }).takenAtMoved(to: gmtDay("2025-02-28"))
        days.apply([.photo("photo-01", PhotoEdits(takenAtOverride: moved))])

        #expect(try ids(on: "2025-02-28", in: days) == ["photo-01"])
        #expect(try ids(on: "2026-12-18", in: days) == ["photo-02"])
        #expect(days.hasDays(before: DayPeriod(.year, containing: try gmtDay("2026-01-01"))))

        days.apply([.photo("photo-01", PhotoEdits(takenAtOverride: .clear))])
        #expect(try ids(on: "2025-02-28", in: days).isEmpty)
        #expect(try ids(on: "2026-12-18", in: days) == ["photo-02", "photo-01"])
    }

    @Test("자정 근처나 다른 시간대에서 찍었을 때, 기기가 아니라 찍은 곳의 날짜에 나와야 한다", arguments: [
        ("2026-10-02T14:59:59Z", 540, "2026-10-02"),
        ("2026-10-02T15:00:00Z", 540, "2026-10-03"),
        ("2026-10-03T03:59:59Z", -240, "2026-10-02"),
        ("2026-10-03T04:00:00Z", -240, "2026-10-03"),
        // 시차가 30분 단위이거나 하루에 가까운 곳.
        ("2026-12-31T18:29:59Z", 330, "2026-12-31"),
        ("2026-12-31T18:30:00Z", 330, "2027-01-01"),
        ("2026-12-31T10:00:00Z", 840, "2027-01-01"),
    ])
    func usesLocalDay(takenAt: String, offset: Int, day: String) throws {
        let original = try photo("a", takenAt, offset: offset)
        let overridden = try photo("b", "2020-01-01T00:00:00Z", override: takenAt, offset: offset)
        let days = PhotoDays(photos: [original, overridden], memos: [])

        #expect(days.days.map(\.date) == [try gmtDay(day)])
        #expect(original.localDay(of: original.takenAt) == day)
    }

    @Test("휴지통에 있는 사진일 때, 날짜별 보기에 나오지 않고 그날 메모는 남아야 한다")
    func trashedPhotosAreHidden() async throws {
        var library = library
        for (index, photo) in library.photos.enumerated() where photo.localDay(of: photo.takenAt) == "2026-10-02" {
            library.photos[index].deletedAt = .now
        }
        let repository = MockPhotoRepository(library: library)
        let days = PhotoDays(photos: try await repository.allPhotos(), memos: try await repository.memos())
        let day = days.day(try gmtDay("2026-10-02"))

        #expect(days.photoCount == 48)
        #expect(day.photos.isEmpty)
        #expect(day.memos.map(\.id) == ["memo-4"])
        #expect(day.spokenSummary == "2026.10.02 금, 사진 없음, 메모 있음")
    }

    @Test("날짜에 남긴 메모일 때만, 그날의 메모로 나와야 한다")
    func onlyDayMemos() {
        let days = PhotoDays(photos: library.photos, memos: library.memos)

        #expect(days.days.flatMap(\.memos).map(\.id) == ["memo-4"])
    }

    // MARK: - 하루

    @Test("하루에 장소가 여러 곳일 때, 찍은 순서대로 한 번씩 적어야 한다")
    func placesFollowTakenOrder() throws {
        let days = PhotoDays(photos: library.photos, memos: library.memos)

        #expect(days.day(try gmtDay("2026-10-02")).title == "10.02 금 · 애월 · 협재")
        #expect(days.day(try gmtDay("2026-11-21")).title == "11.21 토")
    }

    @Test("대표 사진을 고를 때, 즐겨찾기가 먼저이고 없으면 가장 나중에 찍은 사진이어야 한다")
    func coverPrefersFavorite() throws {
        let days = PhotoDays(photos: library.photos, memos: library.memos)

        #expect(days.day(try gmtDay("2026-10-04")).cover?.id == "photo-30")
        #expect(days.day(try gmtDay("2026-12-18")).cover?.id == "photo-02")
    }

    // MARK: - 기간

    @Test("기간을 나눌 때, 한 주는 일요일에 시작하고 달과 해의 경계를 지켜야 한다", arguments: [
        (DayPeriod.Unit.week, "2026-10-03", "2026-09-27", "2026-10-04", "2026.09.27 ~ 10.03"),
        (.week, "2026-10-04", "2026-10-04", "2026-10-11", "2026.10.04 ~ 10.10"),
        (.week, "2026-12-31", "2026-12-27", "2027-01-03", "2026.12.27 ~ 2027.01.02"),
        (.week, "2027-01-01", "2026-12-27", "2027-01-03", "2026.12.27 ~ 2027.01.02"),
        (.month, "2028-02-29", "2028-02-01", "2028-03-01", "2028.02"),
        (.month, "2026-12-31", "2026-12-01", "2027-01-01", "2026.12"),
        (.year, "2026-12-31", "2026-01-01", "2027-01-01", "2026"),
    ])
    func periodBounds(unit: DayPeriod.Unit, day: String, start: String, end: String, title: String) throws {
        let period = DayPeriod(unit, containing: try gmtDay(day))

        #expect(period.start == (try gmtDay(start)))
        #expect(period.end == (try gmtDay(end)))
        #expect(period.title == title)
        #expect(period.next.previous == period)
        #expect(period.previous.end == period.start)
        #expect(period.days.count == Calendar.gmtDays.dateComponents([.day], from: period.start, to: period.end).day)
    }

    @Test("달력을 그릴 때, 1일은 그 요일의 칸에 와야 한다")
    func leadingBlanks() throws {
        #expect(DayPeriod(.month, containing: try gmtDay("2026-10-15")).leadingBlankCount == 4)
        #expect(DayPeriod(.month, containing: try gmtDay("2026-11-15")).leadingBlankCount == 0)
    }

    @Test("연말에 찍은 사진일 때, 한 주에서는 이어지고 달과 해에서는 나뉘어야 한다")
    func yearBoundary() throws {
        let photos = [
            try photo("old", "2026-12-31T14:59:00Z", offset: 540),
            try photo("new", "2026-12-31T15:01:00Z", offset: 540),
        ]
        let days = PhotoDays(photos: photos, memos: [])
        let newYear = try gmtDay("2027-01-01")
        let sections = { (unit: DayPeriod.Unit, date: Date) in
            days.sections(in: DayPeriod(unit, containing: date)).map { "\($0.header?.day ?? "") \($0.cells.map(\.id))" }
        }

        #expect(sections(.week, newYear) == [#"2027.01.01 금 ["new"]"#, #"2026.12.31 목 ["old"]"#])
        #expect(sections(.month, newYear) == [#"2027.01.01 금 ["new"]"#])
        #expect(sections(.year, newYear) == [#"2027.01 · 1장 ["new"]"#])
        #expect(sections(.year, try gmtDay("2026-12-31")) == [#"2026.12 · 1장 ["old"]"#])
    }

    @Test("한 해를 볼 때, 최근 달부터 달마다 한 번씩 나오고 모든 사진이 들어 있어야 한다")
    func yearSections() throws {
        let days = PhotoDays(photos: library.photos, memos: library.memos)
        let sections = days.sections(in: DayPeriod(.year, containing: try gmtDay("2026-06-01")))

        #expect(sections.map(\.id) == ["2026.12", "2026.11", "2026.10", "2026.09", "2026.08", "2026.05", "2026.04", "2026.03"])
        #expect(sections.flatMap(\.cells).count == 60)
    }

    @Test("다른 기간으로 넘어갔을 때, 사진이나 메모가 있는 마지막 날을 고르고 비었으면 첫날을 골라야 한다")
    func landing() throws {
        let days = PhotoDays(photos: library.photos, memos: library.memos)
        let landing = { (day: String) in days.landingDate(in: DayPeriod(.month, containing: try gmtDay(day))).gmtDay }

        #expect(try landing("2026-11-01") == "2026-11-29")
        #expect(try landing("2026-07-15") == "2026-07-01")
        let last = DayPeriod(.month, containing: try #require(days.latestDate))
        #expect(!days.hasDays(after: last))
        #expect(days.hasDays(after: last.previous))
        #expect(!days.hasDays(before: DayPeriod(.month, containing: try gmtDay("2026-03-01"))))
    }
}
