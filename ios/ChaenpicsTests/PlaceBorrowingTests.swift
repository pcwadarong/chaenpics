import Foundation
import SwiftUI
import Testing
@testable import Chaenpics

/// 위치 없는 사진에 같은 날 사진의 장소를 빌려 오는 규칙(#19). 날짜는 기기 시간대가 아니라 찍은 곳 기준이라
/// `TEST_RUNNER_TZ=UTC`로도 돌린다.
struct PlaceBorrowingTests {
    private let library: MockLibrary

    init() throws {
        library = try .load()
    }

    private func mock(_ id: Photo.ID) throws -> Photo { try #require(library.photos.first { $0.id == id }) }

    /// 시각, 시차, 위치만 정한 사진. 위치가 없으면 이름도 없다.
    private func photo(
        _ id: String, _ taken: String, override: String? = nil, offset: Int = 540,
        at location: Coordinate? = nil, name: String? = nil, detail: Bool = true, trashed: Bool = false
    ) throws -> Photo {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(mock("photo-41"))) as? [String: Any])
        let seconds = { (text: String) in try Date(text, strategy: .iso8601).timeIntervalSinceReferenceDate }
        json["id"] = id
        json["takenAtOriginal"] = try seconds(taken)
        json["takenAtOverride"] = try override.map(seconds)
        json["tzOffset"] = offset
        json["lat"] = location?.lat
        json["lng"] = location?.lng
        json["placeName"] = name
        json["placeDetail"] = detail ? name.map { "\($0) · 제주" } : nil
        json["deletedAt"] = trashed ? try seconds(taken) : nil
        return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private static let aewol = Coordinate(lat: 33.463, lng: 126.309)
    private static let hyeopjae = Coordinate(lat: 33.394, lng: 126.2397)
    private static let seogwipo = Coordinate(lat: 33.2541, lng: 126.5601)

    @Test("필름 스캔처럼 위치 없는 사진이면, 같은 날 찍은 시각이 가장 가까운 사진의 장소를 제안해야 한다", arguments: [
        // 16:50의 필름. 협재 16:15(35분)가 애월 15:00(110분)보다 가깝다.
        ("photo-42", "photo-38", "한림읍 · 제주", "16:15"),
        // 15:04의 필름. 장소를 빌려 온 필름(15:00, 4분)도 위치가 있는 사진이다. 협재 14:30(34분)는 10분 안쪽이 아니라 갈리지 않는다.
        ("photo-41", "photo-40", "애월읍 · 제주", "15:00"),
        // 10.03 10:00의 필름. 전날 밤의 애월(23:40)은 다른 날이다.
        ("photo-52", "photo-45", "천지동 · 제주", "11:20"),
    ])
    func suggestsNearestSameDayPlace(id: Photo.ID, sourceId: Photo.ID, title: String, clock: String) throws {
        let places = PlaceBorrowing.suggestions(for: try mock(id), among: library.photos)
        #expect(places.map(\.sourceId) == [sourceId])
        #expect(places.first?.title == title && places.first?.clock == clock)
    }

    @Test("위치가 이미 있거나, 같은 날 위치 있는 사진이 없으면 제안하지 않아야 한다", arguments: ["photo-32", "photo-59"])
    func noSuggestion(id: Photo.ID) throws {
        #expect(PlaceBorrowing.suggestions(for: try mock(id), among: library.photos).isEmpty)
    }

    @Test("가장 가까운 사진과 10분 안쪽으로 차이 나는 다른 장소가 있으면, 갈린 것이라 가까운 순서로 둘 다 내놓아야 한다")
    func splitsWhenNearlyTied() throws {
        let target = try photo("film", "2026-10-02T03:00:00Z")
        let places = PlaceBorrowing.suggestions(for: target, among: [
            target,
            try photo("aewol-5m", "2026-10-02T03:05:00Z", at: Self.aewol, name: "애월"),
            try photo("aewol-10m", "2026-10-02T02:50:00Z", at: Self.aewol, name: "애월"),
            // 가장 가까운 5분에서 10분 더. 경계는 갈린 쪽에 넣는다.
            try photo("hyeopjae-15m", "2026-10-02T03:15:00Z", at: Self.hyeopjae, name: "협재"),
            try photo("seogwipo-16m", "2026-10-02T02:44:00Z", at: Self.seogwipo, name: "서귀포"),
        ])
        #expect(places.map(\.sourceId) == ["aewol-5m", "hyeopjae-15m"], "같은 장소는 한 번만, 가까운 사진으로 나온다")
        #expect(places.map(\.title) == ["애월 · 제주", "협재 · 제주"])
    }

    @Test("휴지통에 있는 사진은 가장 가까워도 후보에서 빼야 한다")
    func skipsTrashed() throws {
        let target = try photo("film", "2026-10-02T03:00:00Z")
        let places = PlaceBorrowing.suggestions(for: target, among: [
            try photo("trashed", "2026-10-02T03:01:00Z", at: Self.aewol, name: "애월", trashed: true),
            try photo("kept", "2026-10-02T05:00:00Z", at: Self.hyeopjae, name: "협재"),
        ])
        #expect(places.map(\.sourceId) == ["kept"])
    }

    @Test("같은 날은 기기 시간대가 아니라 사진마다 찍은 곳의 날짜와 바꾼 날짜로 봐야 한다")
    func sameDayIsLocalDay() throws {
        // 한국 10.03 00:30. UTC로는 10.02라 기기 시간대로 보면 40분 앞의 사진이 같은 날로 잡힌다.
        let target = try photo("film", "2026-10-02T15:30:00Z")
        let places = PlaceBorrowing.suggestions(for: target, among: [
            try photo("before-midnight", "2026-10-02T14:50:00Z", at: Self.aewol, name: "애월"),
            try photo("next-afternoon", "2026-10-03T05:00:00Z", at: Self.hyeopjae, name: "협재"),
        ])
        #expect(places.map(\.sourceId) == ["next-afternoon"])

        // 뉴욕(-4시간)의 10.02 22:00은 UTC로 10.03이지만 찍은 곳에서는 한국의 10.02 23:00과 같은 날이다.
        let seoul = try photo("film", "2026-10-02T14:00:00Z")
        let newYork = try photo("new-york", "2026-10-03T02:00:00Z", offset: -240, at: Self.seogwipo, name: "뉴욕")
        #expect(PlaceBorrowing.suggestions(for: seoul, among: [newYork]).map(\.sourceId) == ["new-york"])
        #expect(PlaceBorrowing.suggestions(for: seoul, among: [newYork]).first?.clock == "22:00")

        // 날짜를 바꾼 사진은 바꾼 날짜로 본다. 파일 날짜가 같은 날이어도 다른 날로 옮겼으면 빠진다.
        let moved = try photo("moved", "2026-09-01T03:00:00Z", override: "2026-10-02T03:00:00Z")
        let movedAway = try photo("moved-away", "2026-10-02T03:10:00Z", override: "2026-10-05T03:10:00Z", at: Self.aewol, name: "애월")
        let stayed = try photo("stayed", "2026-10-02T06:00:00Z", at: Self.hyeopjae, name: "협재")
        #expect(PlaceBorrowing.suggestions(for: moved, among: [movedAway, stayed]).map(\.sourceId) == ["stayed"])
    }

    @Test("빌려 올 값은 바꾼 위치와 두 장소 이름뿐이어야 한다")
    func editsOnlyOverrideAndNames() throws {
        let named = try #require(PlaceBorrowing.suggestions(for: try mock("photo-42"), among: library.photos).first)
        #expect(named.edits == PhotoEdits(
            locationOverride: .set(Self.hyeopjae), placeDetail: .set("한림읍 · 제주"), placeName: .set("협재")
        ))
    }

    /// 이름이 빈 채로 빌려 가면 이름 채우기가 나중에 그 칸을 채우고, 서버는 그 칸이 바뀌었다고 보고 되돌리기를 거절한다.
    @Test("장소 이름이 하나라도 없는 사진은 더 가까워도 빌려 주지 않아야 한다")
    func skipsPhotosWithoutBothNames() throws {
        let target = try photo("film", "2026-10-02T03:00:00Z")
        let candidates = [
            try photo("unnamed", "2026-10-02T03:01:00Z", at: Self.aewol),
            try photo("short-only", "2026-10-02T03:02:00Z", at: Self.aewol, name: "애월", detail: false),
            try photo("named", "2026-10-02T05:00:00Z", at: Self.hyeopjae, name: "협재"),
        ]
        #expect(PlaceBorrowing.suggestions(for: target, among: candidates).map(\.sourceId) == ["named"])
        #expect(PlaceBorrowing.suggestions(for: target, among: Array(candidates.prefix(2))).isEmpty)
    }

    @Test("여러 장을 골랐을 때, 모든 사진의 후보에 있는 장소만 권하고 빌려 주는 사진이 다르면 시각을 빼야 한다")
    func suggestsOnlyPlacesFittingAll() throws {
        let morning = try photo("morning", "2026-10-01T01:00:00Z")
        let noon = try photo("noon", "2026-10-01T01:20:00Z")
        let evening = try photo("evening", "2026-10-01T06:00:00Z")
        let nextDay = try photo("next-day", "2026-10-02T01:00:00Z")
        let located = try photo("located", "2026-10-01T01:10:00Z", at: Self.hyeopjae, name: "한림")
        let lenders = [
            try photo("aewol-am", "2026-10-01T01:05:00Z", at: Self.aewol, name: "애월"),
            try photo("aewol-pm", "2026-10-01T06:05:00Z", at: Self.aewol, name: "애월"),
            try photo("seogwipo-next", "2026-10-02T01:05:00Z", at: Self.seogwipo, name: "서귀포"),
        ]

        let same = PlaceBorrowing.suggestions(forAll: [morning, noon, located], among: lenders)
        #expect(same.map(\.sourceId) == ["aewol-am"] && same.first?.clock == "10:05", "위치가 있는 사진은 보지 않는다")

        let mixed = PlaceBorrowing.suggestions(forAll: [morning, evening], among: lenders)
        #expect(mixed.map(\.title) == ["애월 · 제주"])
        #expect(mixed.first?.clock == nil, "빌려 주는 사진이 사진마다 달라 한 시각을 보이지 않는다")

        #expect(PlaceBorrowing.suggestions(forAll: [morning, nextDay], among: lenders).isEmpty, "날짜가 다르면 겹치는 장소가 없다")
        #expect(PlaceBorrowing.suggestions(forAll: [located], among: lenders).isEmpty, "모두 위치가 있으면 권할 것이 없다")
    }

    @Test("날짜가 달라 같은 이름의 장소를 서로 다른 사진에서 빌려 올 때, 그 자리들이 500m 넘게 떨어져 있으면 권하지 않아야 한다")
    func skipsSameNameFarApart() throws {
        let today = try photo("today", "2026-10-01T01:00:00Z")
        let tomorrow = try photo("tomorrow", "2026-10-02T01:00:00Z")
        let near = Coordinate(lat: Self.aewol.lat + 0.0027, lng: Self.aewol.lng)
        let far = Coordinate(lat: Self.aewol.lat + 0.0054, lng: Self.aewol.lng)
        #expect(Self.aewol.distance(to: near) < 500 && Self.aewol.distance(to: far) > 500)
        for (spot, suggests) in [(near, true), (far, false)] {
            let lenders = [
                try photo("aewol-today", "2026-10-01T01:05:00Z", at: Self.aewol, name: "애월"),
                try photo("aewol-tomorrow", "2026-10-02T01:05:00Z", at: spot, name: "애월"),
            ]
            let places = PlaceBorrowing.suggestions(forAll: [today, tomorrow], among: lenders)
            #expect(places.map(\.location) == (suggests ? [Self.aewol] : []), "\(spot)")
        }
    }

    @Test("같은 날 사진끼리는 같은 이름의 자리가 500m 넘게 떨어져 있어도 권하되, 자리마다 시각과 함께 따로 보여야 한다")
    func splitsSameNameFarApartOnOneDay() throws {
        let morning = try photo("morning", "2026-10-01T01:00:00Z")
        let noon = try photo("noon", "2026-10-01T01:20:00Z")
        let near = Coordinate(lat: Self.aewol.lat + 0.0027, lng: Self.aewol.lng)
        let far = Coordinate(lat: Self.aewol.lat + 0.0054, lng: Self.aewol.lng)
        for (spot, rows) in [(near, 1), (far, 2)] {
            let lenders = [
                try photo("aewol-a", "2026-10-01T00:55:00Z", at: Self.aewol, name: "애월"),
                try photo("aewol-b", "2026-10-01T01:25:00Z", at: spot, name: "애월"),
            ]
            let places = PlaceBorrowing.suggestions(forAll: [morning, noon], among: lenders)
            #expect(places.count == rows, "\(spot)")
            if rows == 1 {
                #expect(places.first?.location == Self.aewol && places.first?.clock == nil, "가까우면 한 줄이고 빌려 주는 사진이 달라 시각을 뺀다")
            } else {
                #expect(places.map(\.location) == [Self.aewol, far] && places.map(\.clock) == ["09:55", "10:25"])
            }
        }
    }

    @Test("지도에서 고른 자리는 주소가 있으면 이름을 함께, 없으면 좌표만 넣어야 한다")
    func pickedPlaceEdits() throws {
        let address = PlaceAddress(countryCode: "KR", administrativeArea: "제주특별자치도", locality: "제주시", subLocality: "애월읍")
        let named = BorrowedPlace(picked: Self.aewol, names: PlaceNames(address))
        #expect(named.sourceId == nil && named.clock == nil && named.title == "애월읍 · 제주")
        #expect(named.edits == PhotoEdits(locationOverride: .set(Self.aewol), placeDetail: .set("애월읍 · 제주"), placeName: .set("애월")))

        let sea = BorrowedPlace(picked: Self.aewol, names: nil)
        #expect(sea.title == "고른 위치")
        #expect(sea.edits == PhotoEdits(locationOverride: .set(Self.aewol)), "이름 칸은 건드리지 않는다")
    }
}

/// 장소를 빌려 오는 저장과 되돌리기. 확인 전에는 저장하지 않는다(AGENTS.md 0-6).
@MainActor
struct PlaceBorrowFlowTests {
    private let base: MockPhotoRepository

    init() throws {
        base = MockPhotoRepository(library: try .load())
    }

    private func suggestion(for id: Photo.ID) async throws -> BorrowedPlace {
        try #require(PlaceBorrowing.suggestions(for: try await base.photo(id: id), among: try await base.allPhotos()).first)
    }

    @Test("확인하기 전에는 저장하지 않고, 저장하면 바꾼 위치에만 들어가며, 되돌리면 위치가 없던 때로 돌아와야 한다")
    func confirmSaveAndUndo() async throws {
        let editor = PhotoEditor(repository: base)
        let screen = PhotoLibrary.loader(repository: base, editor: editor)
        await screen.load()
        let place = try await suggestion(for: "photo-42")
        #expect(screen.value?.placeSuggestions(for: "photo-42") == [place])

        let form = BatchForm(target: BatchTarget(action: .place(place), photos: [try await base.photo(id: "photo-42")]), editor: editor)
        #expect(form.target.title == "장소 빌려 오기" && form.target.confirmTitle == "1장 이 장소 넣기")
        #expect(form.target.detail == "고른 사진 1장에 같은 날 16:15에 찍은 사진의 장소(한림읍 · 제주)를 넣어요. 파일의 위치 정보는 그대로예요")
        #expect(try await base.photo(id: "photo-42").location == nil, "시트를 열고 확인을 기다리는 동안에는 저장하지 않는다")

        #expect(await form.save())
        screen.applySavedEdits()
        let saved = try await base.photo(id: "photo-42")
        #expect(saved.locationOverride == place.location && saved.lat == nil && saved.lng == nil)
        #expect(saved.placeName == "협재" && saved.placeDetail == "한림읍 · 제주")
        #expect(screen.value?.info(of: "photo-42")?.photo == saved, "화면의 값이 저장소와 같다")
        #expect(screen.value?.placeSuggestions(for: "photo-42") == [], "위치가 생겼으니 더 제안하지 않는다")

        let change = try #require(editor.batchChanges.last)
        #expect(change.summary == "사진 1장에 같은 날 사진의 장소를 넣었어요")
        #expect(change.undoTitle == "장소 빌려 오기 되돌리기" && change.undoDetail == "사진 1장을 장소를 빌려 오기 전으로 되돌려요")

        try await editor.undo(change)
        screen.applySavedEdits()
        let back = try await base.photo(id: "photo-42")
        #expect(back.location == nil && back.placeName == nil && back.placeDetail == nil)
        #expect(screen.value?.info(of: "photo-42")?.photo == back)
        #expect(screen.value?.placeSuggestions(for: "photo-42") == [place])
        #expect(editor.batchChanges.isEmpty)
    }

    @Test("여러 장이면 위치 없는 사진의 장 수를 확인받고 한 기록으로 넣어, 한 번에 되돌려야 한다")
    func severalPhotosConfirmCount() async throws {
        let editor = PhotoEditor(repository: base)
        let place = try await suggestion(for: "photo-42")
        let photos = [try await base.photo(id: "photo-42"), try await base.photo(id: "photo-43"), try await base.photo(id: "photo-32")]
        let form = BatchForm(target: BatchTarget(action: .place(place), photos: photos), editor: editor)
        #expect(form.target.detail.hasPrefix("고른 사진 3장 중 위치 없는 2장에 같은 날 16:15에"))
        #expect(form.target.confirmTitle == "2장 이 장소 넣기")

        #expect(await form.save())
        let aewol = try await base.photo(id: "photo-32")
        #expect(aewol.locationOverride == nil && aewol.placeName == "애월", "위치가 있던 사진은 덮지 않는다")
        let change = try #require(editor.batchChanges.last)
        #expect(change.count == 2)

        try await editor.undo(change)
        #expect(try await base.photo(id: "photo-42").location == nil)
        #expect(try await base.photo(id: "photo-43").location == nil)
    }

    @Test("확인한 뒤 그사이에 위치가 생긴 사진이 있으면, 아무것도 넣지 않고 바뀐 장 수로 다시 확인받아야 한다")
    func stopsWhenLocationAppeared() async throws {
        let editor = PhotoEditor(repository: base)
        let place = try await suggestion(for: "photo-42")
        let photos = [try await base.photo(id: "photo-42"), try await base.photo(id: "photo-43")]
        let form = BatchForm(target: BatchTarget(action: .place(place), photos: photos), editor: editor)
        _ = try await base.editPhotos(
            ["photo-43": PhotoEdits(locationOverride: .set(Coordinate(lat: 33.463, lng: 126.309)))],
            confirmedCount: nil, changeId: PhotoChange.newId()
        )

        #expect(await !form.save())
        #expect(form.errorMessage == "그 사이에 위치가 생긴 사진이 있어서 아무것도 바꾸지 않았어요. 다시 확인해 주세요")
        #expect(try await base.photo(id: "photo-42").location == nil)
        #expect(!form.isConfirming && form.target.changingPhotos.map(\.id) == ["photo-42"])
    }

    @Test("후보가 갈리면 시트는 고를 때까지 넣기 버튼이 없고, 고른 장소만 넣어야 한다", .timeLimit(.minutes(1)))
    func splitSheetWaitsForPick() async throws {
        let editor = PhotoEditor(repository: base)
        let photos = try await base.allPhotos()
        let film = try await base.photo(id: "photo-42")
        let sources = ["photo-38", "photo-36"].compactMap { id in photos.first { $0.id == id } }
        let places = sources.compactMap(BorrowedPlace.init(source:))
        try #require(places.count == 2)
        var savedCount = 0
        let screen = try HostedScreen(
            PlaceBorrowSheet(target: PlaceBorrowTarget(photos: [film], places: places), editor: editor, saved: { savedCount += 1 })
        )
        try await screen.find("같은 날 비슷한 때에 찍은 사진의 장소가 2곳이에요. 넣을 곳을 골라 주세요")
        #expect(!screen.exists("1장 이 장소 넣기"))

        try await screen.tap("애월읍 · 제주, 12:50에 찍은 사진의 장소")
        try await screen.find("1장 이 장소 넣기")
        #expect(try await base.photo(id: "photo-42").location == nil, "고르기만 해서는 저장하지 않는다")
        #expect(screen.element("애월읍 · 제주, 12:50에 찍은 사진의 장소")?.isSelected == true)

        try await screen.tap("1장 이 장소 넣기")
        for _ in 0..<500 where savedCount == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(savedCount == 1)
        #expect(try await base.photo(id: "photo-42").placeDetail == "애월읍 · 제주")
    }

    @Test("사진 정보는 위치가 없을 때만 장소 칸을 보이고, 갈렸으면 고르기 버튼을 보여야 한다", .timeLimit(.minutes(1)))
    func infoCard() async throws {
        let editor = PhotoEditor(repository: base)
        let screen = PhotoLibrary.loader(repository: base, editor: editor)
        await screen.load()
        let library = try #require(screen.value)
        let film = try #require(library.info(of: "photo-42"))
        var opened = 0
        let card = { (places: [BorrowedPlace]) in
            PhotoInfoView(
                info: film, repository: base, dateChange: nil, changeDate: {}, changeRollDate: { _ in }, undoDateChange: { _ in }, changeTags: {},
                editMemo: { _ in }, editLink: { _ in }, removedMemo: nil, removedLink: nil, undoRemoval: { _ in },
                turnLiveVideo: { _ in }, placeSuggestions: places, borrowPlace: { opened += 1 }
            )
        }
        let places = library.placeSuggestions(for: "photo-42")
        let single = try HostedScreen(ScrollView { card(places) })
        try await single.find("위치가 없어요. 같은 날 16:15에 찍은 사진의 장소는, 한림읍 · 제주")
        try await single.tap("이 장소 쓰기")
        #expect(opened == 1)

        let lender = try #require(library.info(of: "photo-36")?.photo)
        let extra = try #require(BorrowedPlace(source: lender))
        let split = try HostedScreen(ScrollView { card(places + [extra]) })
        try await split.find("장소 고르기")
        #expect(!split.exists("이 장소 쓰기"))

        let none = try HostedScreen(ScrollView { card([]) })
        try await none.find("위치, 없음")
        #expect(!none.exists("이 장소 쓰기") && !none.exists("장소 고르기"))
    }
}
