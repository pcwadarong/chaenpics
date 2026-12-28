import Foundation
import Testing
@testable import Chaenpics

struct TripListTests {
    private let library: MockLibrary

    init() throws {
        library = try .load()
    }

    private func folder(_ id: String, _ name: String, parent: String? = "folder-travel") -> Folder {
        Folder(id: id, parentId: parent, name: name, sortOrder: 0, coverPhotoId: nil, offlinePinned: false, updatedAt: .distantPast)
    }

    /// 목데이터 사진 한 장을 본떠 id, 폴더, 찍은 날(GMT 정오, 시차 0)만 바꾼다.
    private func photos(_ specs: [(id: String, folder: Folder.ID, day: String)]) throws -> [Photo] {
        let base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(library.photos[0])) as! [String: Any]
        return try specs.map { spec in
            var json = base
            json["id"] = spec.id
            json["folderId"] = spec.folder
            json["takenAtOriginal"] = try #require(DayText.date(of: spec.day)).addingTimeInterval(12 * 3600).timeIntervalSinceReferenceDate
            json["takenAtOverride"] = nil
            json["tzOffset"] = 0
            json["deletedAt"] = nil
            return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: json))
        }
    }

    private func travel(folders: [Folder], photos: [Photo]) throws -> FolderDetail {
        try FolderDetail(
            folderId: "folder-travel", folders: library.folders.filter { $0.id == "folder-travel" || $0.id == "folder-inbox" } + folders,
            photos: photos, tags: [], photoTags: [], similarGroups: [], similarMembers: [], inboxId: "folder-inbox"
        )
    }

    // MARK: - 기간

    @Test("날짜가 틀린 사진 몇 장이 몇 년 떨어져 섞였을 때, 그 날은 기간에서 빠져야 한다")
    func periodDropsStrayDays() throws {
        let days = ["2026-10-01", "2026-10-02", "2026-10-02", "2026-10-04", "2019-01-01", "2030-05-05"]
        let period = try #require(TripPeriod(days: days))

        #expect(period == TripPeriod(first: "2026-10-01", last: "2026-10-04"))
    }

    @Test("사진이 이어지며 두 달 넘게 간 여행일 때, 기간은 처음 날부터 끝 날까지 잘리지 않아야 한다")
    func periodKeepsLongTrip() throws {
        // 2025-12-01부터 2026-02-26까지 사흘마다 한 장. 예전 규칙(가운데 날에서 30일)이면 앞뒤가 잘렸다.
        let start = try #require(TripPeriod.ordinal(of: "2025-12-01"))
        let days = stride(from: 0, through: 87, by: 3).map { Self.day(start + $0) }
        let period = try #require(TripPeriod(days: days))

        #expect(period == TripPeriod(first: "2025-12-01", last: "2026-02-26"))
    }

    @Test("찍은 날 사이가 7일 넘게 빈 곳이 있을 때, 기간은 사진이 가장 많은 묶음의 처음과 끝이어야 한다")
    func periodSplitsAtGap() throws {
        // 여행 뒤 2주 만에 받은 필름 스캔 세 장은 다른 묶음이다.
        let trip = ["2026-10-01", "2026-10-02", "2026-10-03", "2026-10-05"]
        let scans = ["2026-10-20", "2026-10-20", "2026-10-21"]
        #expect(TripPeriod(days: trip + scans) == TripPeriod(first: "2026-10-01", last: "2026-10-05"))
        // 꼭 7일이 비면 이어진 것으로 본다.
        #expect(TripPeriod(days: ["2026-10-01", "2026-10-08"]) == TripPeriod(first: "2026-10-01", last: "2026-10-08"))
        #expect(TripPeriod(days: ["2026-10-01", "2026-10-09", "2026-10-09"]) == TripPeriod(first: "2026-10-09", last: "2026-10-09"))
    }

    @Test("사진 수가 같은 묶음이 둘일 때, 기간은 뒤의 묶음이어야 한다")
    func periodTiePicksLater() {
        #expect(TripPeriod(days: ["2026-03-01", "2026-03-02", "2026-05-01", "2026-05-02"]) == TripPeriod(first: "2026-05-01", last: "2026-05-02"))
        // 날짜가 초기화된 카메라는 옛 날짜로 찍는다. 같은 장 수여도 그쪽을 기간으로 쓰지 않는다.
        #expect(TripPeriod(days: ["2000-01-01", "2000-01-01", "2026-10-03", "2026-10-04"]) == TripPeriod(first: "2026-10-03", last: "2026-10-04"))
    }

    /// 1970-01-01에서 며칠째인 날을 "2026-10-01"로. UTC로 세어 시험 기기의 시간대와 상관없다.
    private static func day(_ ordinal: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ordinal) * 86_400)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    @Test("기간 글은 연도 머리글과 같은 해면 연도를 빼고, 해가 다르면 연도를 적어야 한다")
    func periodText() {
        #expect(TripPeriod(first: "2026-10-01", last: "2026-10-04").text(in: 2026) == "10.01–10.04")
        #expect(TripPeriod(first: "2026-10-01", last: "2026-10-01").text(in: 2026) == "10.01")
        #expect(TripPeriod(first: "2025-12-30", last: "2026-01-02").text(in: 2025) == "2025.12.30–2026.01.02")
        #expect(TripPeriod(first: "2019-05-01", last: "2019-05-03").text(in: 2026) == "2019.05.01–2019.05.03")
    }

    @Test("날 수 계산은 달력과 같아야 한다")
    func ordinalMatchesCalendar() throws {
        for day in ["1970-01-01", "2000-02-29", "2024-03-01", "2026-12-31"] {
            let date = try #require(DayText.date(of: day))
            #expect(TripPeriod.ordinal(of: day) == Int(date.timeIntervalSince1970 / 86_400))
        }
        #expect(TripPeriod.ordinal(of: "날짜 아님") == nil)
    }

    // MARK: - 이름

    @Test("이름 앞의 연·월만 날짜로 읽고, 숫자가 이어지거나 달이 틀리면 연도까지만 읽어야 한다")
    func nameDates() {
        #expect(TripName("2026.10 제주")?.prefix == "2026-10")
        #expect(TripName("2026.3 오사카")?.prefix == "2026-03")
        #expect(TripName("2025 도쿄")?.prefix == "2025")
        #expect(TripName("2025.13 어딘가")?.prefix == "2025")
        #expect(TripName("20261003 부산") == nil)
        #expect(TripName("제주 2026") == nil)
    }

    // MARK: - 목록

    @Test("여행 폴더일 때, 최근 여행이 위이고 연도로 나뉘며 날짜 없는 여행과 빈 여행도 빠지지 않아야 한다")
    func tripsByYear() throws {
        let folders = [
            folder("t-jeju", "2026.10 제주"),
            folder("t-jeju-day", "1일차", parent: "t-jeju"),
            folder("t-osaka", "오사카"),
            folder("t-tokyo", "2025 도쿄"),
            folder("t-busan", "부산"),
            folder("t-empty", "2024.05 강릉"),
            folder("t-nodate", "언젠가"),
        ]
        let photos = try photos([
            ("p1", "t-jeju", "2026-10-01"), ("p2", "t-jeju-day", "2026-10-03"), ("p3", "t-jeju-day", "2019-01-01"),
            ("p4", "t-osaka", "2026-03-10"),
            ("p5", "t-tokyo", "2025-07-01"), ("p6", "t-tokyo", "2025-07-05"),
            // 이름이 없으면 사진의 날짜로 자리를 정한다. 이름의 해와 사진이 달라도 이름이 이긴다.
            ("p7", "t-busan", "2025-08-15"),
        ])
        let detail = try travel(folders: folders, photos: photos)

        #expect(detail.isTripList)
        #expect(detail.trips.map(\.title) == ["2026", "2025", "2024", "날짜 없음"])
        #expect(detail.trips.map { $0.trips.map(\.card.folder.name) } == [
            ["2026.10 제주", "오사카"], ["부산", "2025 도쿄"], ["2024.05 강릉"], ["언젠가"],
        ])
        let jeju = try #require(detail.trips.first?.trips.first)
        // 하위 폴더의 사진까지 세고, 튀는 날짜는 기간에서만 뺀다.
        #expect(jeju.card.photoCount == 3)
        #expect(jeju.period == TripPeriod(first: "2026-10-01", last: "2026-10-03"))
        #expect(detail.trips[2].trips[0].period == nil)
    }

    @Test("여행 폴더가 아닐 때, 여행 목록이 아니라 하위 폴더 줄로 보여야 한다")
    func onlyTravelRootIsTripList() throws {
        let jeju = try FolderDetail(
            folderId: "folder-jeju", folders: library.folders, photos: library.photos, tags: [], photoTags: [],
            similarGroups: [], similarMembers: [], inboxId: "folder-inbox"
        )
        #expect(!jeju.isTripList)
        #expect(jeju.trips.isEmpty)
    }

    // MARK: - 홈

    @Test("맨 위에 여행 폴더가 있을 때만, 홈에 여행 칸과 여행 수가 있어야 한다")
    func homeTravelCell() throws {
        let home = try FolderHome(folders: library.folders, photos: library.photos, memos: [], inboxId: "folder-inbox")
        #expect(home.travel?.id == "folder-travel")
        #expect(home.tripCount == 1)

        let renamed = library.folders.map { $0.id == "folder-travel" ? $0.renamed(to: "다녀온 곳") : $0 }
        let without = try FolderHome(folders: renamed, photos: library.photos, memos: [], inboxId: "folder-inbox")
        #expect(without.travel == nil)
    }

    // MARK: - 많은 사진

    @Test("사진 1만 6천 장, 여행 100개일 때, 목록 값을 계산하는 데 오래 걸리지 않아야 한다")
    func manyTrips() throws {
        let trips = (0..<100).map { folder("t\($0)", String(format: "%04d.%02d 여행%d", 2016 + $0 / 12, $0 % 12 + 1, $0)) }
        let specs = (0..<16_000).map { index in
            let trip = index % 100
            let day = String(format: "%04d-%02d-%02d", 2016 + trip / 12, trip % 12 + 1, index % 5 + 1)
            return (id: "m\(index)", folder: "t\(trip)", day: day)
        }
        let photos = try photos(specs)

        let clock = ContinuousClock()
        var detail: FolderDetail?
        let load = clock.measure { detail = try? travel(folders: trips, photos: photos) }
        let shown = try #require(detail)
        var years: [TripYear] = []
        let draw = clock.measure { years = shown.trips }

        #expect(years.flatMap(\.trips).count == 100)
        #expect(years.first?.year == 2024)
        print("trip list: load \(load), draw \(draw)")
        // 읽을 때 한 번만 사진을 훑고, 그릴 때는 여행 100개만 다시 정렬한다.
        #expect(draw < .milliseconds(20))
        #expect(load < .seconds(2))

        // 저장이 끝날 때마다 Loader가 메인 스레드에서 다시 만드는 시간(`applySavedEdits` → `FolderDetail.apply`).
        // 맥의 시뮬레이터에서 최적화 빌드(-O)는 약 77ms, 이 시험이 도는 디버그 빌드는 260~290ms였다(2026-12-29, 5회).
        // 크게 늘면 메인 스레드 밖으로 옮기거나 바뀐 사진만 다시 계산할 때다.
        var edited = shown
        let save = clock.measure { edited.apply([.photo("m0", PhotoEdits(favorite: true))]) }
        print("trip list: rebuild after save \(save)")
        #expect(save < .seconds(1))
    }

    // MARK: - 칩

    @Test("다른 이름일 때 칩을 고른 채 폴더 이름을 여행으로 바꿨을 때, 여행 목록은 사진을 거르지 않아야 한다")
    func tripListIgnoresChosenChips() throws {
        let tag = try #require(library.tags.first)
        var chosen = PhotoFilter(favoritesOnly: true)
        chosen.toggle(tag.id)
        let travel = try FolderDetail(
            folderId: "folder-travel", folders: library.folders, photos: library.photos, tags: library.tags, photoTags: library.photoTags,
            similarGroups: [], similarMembers: [], inboxId: "folder-inbox"
        )
        let jeju = try FolderDetail(
            folderId: "folder-jeju", folders: library.folders, photos: library.photos, tags: library.tags, photoTags: library.photoTags,
            similarGroups: [], similarMembers: [], inboxId: "folder-inbox"
        )

        #expect(travel.chipFilter(chosen).isEmpty)
        #expect(jeju.chipFilter(chosen).favoritesOnly)
    }
}
