import Foundation
import Testing
@testable import Chaenpics

/// 고른 사진에 장소 넣기(선택 막대의 "장소"). 위치 없는 사진에만 넣고, 장 수를 확인받고, 한 번에 되돌린다(AGENTS.md 0-6).
@MainActor
struct BatchPlaceTests {
    private struct FixedLookup: PlaceLookup {
        var address: PlaceAddress?
        var error: (any Error)?
        func address(at coordinate: Coordinate) async throws -> PlaceAddress? {
            if let error { throw error }
            return address
        }
    }

    private static let aewolAddress = PlaceAddress(
        countryCode: "KR", administrativeArea: "제주특별자치도", locality: "제주시", subLocality: "애월읍"
    )
    private static let spot = Coordinate(lat: 33.4631, lng: 126.3092)

    private let base: MockPhotoRepository

    init() throws {
        base = MockPhotoRepository(library: try .load())
    }

    /// 필름(위치 없음) 두 장과 위치가 있는 사진 한 장.
    private func picked() async throws -> [Photo] {
        [try await base.photo(id: "photo-42"), try await base.photo(id: "photo-43"), try await base.photo(id: "photo-32")]
    }

    private func form(
        _ photos: [Photo], editor: PhotoEditor, lookup: FixedLookup = FixedLookup(address: aewolAddress)
    ) -> BatchPlaceForm {
        let form = BatchPlaceForm(photos: photos, editor: editor, lookup: lookup, search: { _, _ in [] })
        form.search.moved(to: Self.spot)
        return form
    }

    @Test("지도에서 고른 자리는 위치 없는 사진에만 넣고, 다른 사진은 그대로이며, 되돌리면 넣은 사진만 위치가 없던 때로 돌아와야 한다")
    func mapPickFillsOnlyMissing() async throws {
        let editor = PhotoEditor(repository: base)
        let screen = PhotoLibrary.loader(repository: base, editor: editor)
        await screen.load()
        let before = try await base.allPhotos()
        let form = form(try await picked(), editor: editor)

        await form.pickMapCenter()
        let target = try #require(form.picker.batch?.target)
        #expect(target.title == "장소 넣기" && target.confirmTitle == "2장 이 장소 넣기")
        #expect(target.detail == "고른 사진 3장 중 위치 없는 2장에 고른 장소(애월읍 · 제주)를 넣어요. 파일의 위치 정보는 그대로예요")
        #expect(try await base.allPhotos() == before, "막대에 올리기만 해서는 저장하지 않는다")

        #expect(await form.picker.startSaving()?.value == true)
        let after = try await base.allPhotos()
        for id in ["photo-42", "photo-43"] {
            let photo = try #require(after.first { $0.id == id })
            #expect(photo.locationOverride == Self.spot && photo.lat == nil && photo.lng == nil)
            #expect(photo.placeName == "애월" && photo.placeDetail == "애월읍 · 제주")
        }
        let untouched = { (photos: [Photo]) in photos.filter { !["photo-42", "photo-43"].contains($0.id) } }
        #expect(untouched(after) == untouched(before), "위치가 있던 사진(photo-32)과 고르지 않은 사진은 그대로다")

        screen.applySavedEdits()
        #expect(screen.value?.info(of: "photo-42")?.photo == after.first { $0.id == "photo-42" }, "화면이 저장한 값으로 바로 바뀐다")

        let change = try #require(editor.batchChanges.last)
        #expect(change.count == 2)
        #expect(change.summary == "사진 2장에 고른 장소를 넣었어요")
        #expect(change.undoTitle == "장소 넣기 되돌리기" && change.undoDetail == "사진 2장을 모두 장소를 넣기 전으로 되돌려요")

        try await editor.undo(change)
        #expect(try await base.allPhotos() == before)
        screen.applySavedEdits()
        #expect(screen.value?.info(of: "photo-42")?.photo.location == nil)
    }

    @Test("주소가 없는 자리면 좌표만 넣고, 이름을 묻지 못하면 막대에 올리지 않아야 한다")
    func namingOutcomes() async throws {
        let editor = PhotoEditor(repository: base)
        let sea = form(try await picked(), editor: editor, lookup: FixedLookup(address: nil))
        await sea.pickMapCenter()
        #expect(sea.picked == BorrowedPlace(picked: Self.spot, names: nil))
        #expect(sea.picker.batch?.target.detail
            == "고른 사진 3장 중 위치 없는 2장에 고른 위치를 넣어요. 주소가 없는 곳이라 장소 이름은 비워 둬요. 파일의 위치 정보는 그대로예요")
        #expect(await sea.picker.startSaving()?.value == true)
        let film = try await base.photo(id: "photo-42")
        #expect(film.locationOverride == Self.spot && film.placeName == nil && film.placeDetail == nil)

        let offline = form(try await picked(), editor: editor, lookup: FixedLookup(error: PlaceLookupUnavailable()))
        await offline.pickMapCenter()
        #expect(offline.picker.batch == nil)
        #expect(offline.namingMessage == "장소 이름을 찾지 못했어요. 인터넷 연결을 확인해 주세요")
    }

    @Test("지도를 옮기면 지도에서 고른 자리는 내리고, 권한 장소는 그대로 두어야 한다")
    func mapMoveClearsMapPick() async throws {
        let editor = PhotoEditor(repository: base)
        let form = form(try await picked(), editor: editor)
        await form.pickMapCenter()
        form.search.moved(to: Coordinate(lat: 33.46312, lng: 126.30921))
        form.mapMoved()
        #expect(form.picked != nil, "50m 안쪽은 같은 자리다")
        form.search.moved(to: Coordinate(lat: 33.5, lng: 126.5))
        form.mapMoved()
        #expect(form.picker.batch == nil)

        let lender = try #require(BorrowedPlace(source: try await base.photo(id: "photo-32")))
        form.pick(lender)
        form.search.moved(to: Self.spot)
        form.mapMoved()
        #expect(form.picked == lender)
    }

    @Test("같은 날 사진의 장소는 다 읽은 뒤 고른 사진 모두에 맞는 것만 권하고, 날짜가 다르면 권하지 않아야 한다")
    func loadsCommonSuggestions() async throws {
        let editor = PhotoEditor(repository: base)
        let film = try await base.photo(id: "photo-42")
        let single = BatchPlaceForm(photos: [film], editor: editor)
        await single.loadSuggestions(from: base)
        #expect(single.suggestions.map(\.title) == ["한림읍 · 제주"])
        #expect(single.picker.batch == nil, "권하기만 하고 막대에 올리지 않는다")

        let otherDay = try await base.photo(id: "photo-52")
        let mixed = BatchPlaceForm(photos: [film, otherDay], editor: editor)
        await mixed.loadSuggestions(from: base)
        #expect(mixed.suggestions.isEmpty)
    }

    @Test("저장했는데 응답만 받지 못했을 때, 다른 장소를 고를 수 없고 다시 눌러도 한 번만 넣으며 한 번에 되돌려야 한다")
    func lostResponseIsReplayed() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let before = try await base.allPhotos()
        let form = form(try await picked(), editor: editor)
        await form.pickMapCenter()
        let action = form.picker.batch?.target.action

        #expect(await form.picker.startSaving()?.value == false)
        #expect(form.picker.isUncertain && !form.picker.canPick)
        form.pick(try #require(BorrowedPlace(source: try await base.photo(id: "photo-32"))))
        form.search.moved(to: Coordinate(lat: 33.5, lng: 126.5))
        form.mapMoved()
        await form.pickMapCenter()
        #expect(form.picker.batch?.target.action == action, "답을 잃은 뒤에는 같은 값으로만 다시 보낸다")

        let saved = try await base.allPhotos()
        #expect(await form.picker.startSaving()?.value == true)
        #expect(try await base.allPhotos() == saved)
        let change = try #require(editor.batchChanges.last)
        #expect(editor.batchChanges.count == 1 && change.count == 2)

        try await editor.undo(change)
        #expect(try await base.allPhotos() == before)
    }

    @Test("선택 바의 장소는 모두 위치가 있으면 꺼지고, 같은 날 사진의 장소를 넣으면 고르기가 끝나며 그리드에 바로 보여야 한다", .timeLimit(.minutes(1)))
    func fromSelectionBar() async throws {
        let library = try MockLibrary.load()
        let base = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: base)
        let screen = try HostedScreen(FolderScreen(
            folder: try #require(library.folders.first { $0.id == "folder-jeju-day1" }), parents: [], repository: base,
            editor: editor, open: { _ in }
        ), pushed: true)
        let labels = { screen.elements.compactMap(\.accessibilityLabel) }
        try await waitUntil { labels().contains { $0.hasPrefix("필름 사진") } }
        let film = try #require(labels().first { $0.hasPrefix("필름 사진") })
        let located = try #require(labels().first { $0.hasPrefix("사진, ") && $0.contains(" · ") })
        let placedFilms = { labels().count { $0.hasPrefix("필름 사진") && $0.contains(" · ") } }
        let placedBefore = placedFilms()
        try await screen.tap("선택")
        try await screen.find("선택 취소")

        try await screen.tap(located)
        #expect(try await !screen.find("고른 사진 장소").isEnabled, "위치가 있는 사진만 골랐다")
        try await screen.tap(located)
        try await screen.tap(film)
        try await screen.tap("고른 사진 장소")
        try await screen.find("1장 장소 넣기")
        try await waitUntil { labels().contains { $0.hasSuffix("찍은 사진의 장소") } }
        let row = try #require(labels().first { $0.hasSuffix("찍은 사진의 장소") })
        try await screen.tap(row)
        try await screen.tap("1장 이 장소 넣기")
        try await screen.find("선택")
        #expect(editor.batchChanges.map(\.count) == [1])
        try await waitUntil { placedFilms() > placedBefore }
        #expect(placedFilms() == placedBefore + 1, "넣은 필름 한 장만 장소가 생긴다")
    }
}
