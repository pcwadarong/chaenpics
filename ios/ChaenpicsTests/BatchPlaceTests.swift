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

    /// 문이 열릴 때까지 답하지 않는 주소 묻기.
    private struct GatedLookup: PlaceLookup {
        let gate: Gate
        var address: PlaceAddress?
        func address(at coordinate: Coordinate) async throws -> PlaceAddress? {
            _ = await gate.enter()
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

    private static let elsewhere = Coordinate(lat: 33.2541, lng: 126.5601)

    /// 다른 기기가 위치를 넣은 것처럼 서버의 값만 바꾼다.
    private static func addLocation(_ ids: [Photo.ID], in repository: MockPhotoRepository) async throws {
        _ = try await repository.editPhotos(
            Dictionary(uniqueKeysWithValues: ids.map { ($0, PhotoEdits(locationOverride: .set(elsewhere))) }),
            confirmedCount: ids.count, changeId: PhotoChange.newId()
        )
    }

    @Test("실제 저장소: 첫 보내기가 닿지 못한 사이 한 장에 위치가 생기면 그 사진은 덮지 않고 새 장 수로 확인받으며, 앞의 파일을 보류한 뒤에야 새 id로 넣어야 한다")
    func lostRequestThenLocationElsewhere() async throws {
        let server = try WriteServer()
        let down = HitCount()
        server.setMode { _, _ in down.value == 0 ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let editor = PhotoEditor(repository: repository)
        let all = try await repository.allPhotos()
        let photos = try ["photo-42", "photo-43", "photo-32"].map { id in try #require(all.first { $0.id == id }) }
        let form = BatchPlaceForm(photos: photos, editor: editor, lookup: FixedLookup(address: Self.aewolAddress), search: { _, _ in [] })
        form.search.moved(to: Self.spot)
        await form.pickMapCenter()
        #expect(await form.picker.startSaving()?.value == false)
        #expect(form.picker.isUncertain)
        let first = try #require(await repository.state().unsent.first?.changeId)

        down.add()
        server.changeElsewhere { seed in
            for i in seed.library.photos.indices where seed.library.photos[i].id == "photo-43" {
                seed.library.photos[i].locationOverride = Self.elsewhere
            }
        }
        let location = { (id: Photo.ID) in server.photos.first { $0.id == id }?.locationOverride }
        #expect(await form.picker.startSaving()?.value == false)
        let batch = try #require(form.picker.batch)
        #expect(!batch.isUncertain && !batch.isConfirming)
        #expect(batch.errorMessage == "그 사이에 위치가 생긴 사진이 있어서 아무것도 바꾸지 않았어요. 다시 확인해 주세요")
        #expect(batch.target.changingIds == ["photo-42"])

        // 앞의 요청은 늦게 닿을 수 있어 그 파일을 저절로 지우지 않는다. 새 값은 그 파일이 풀릴 때까지 막힌다.
        batch.confirmAgain()
        #expect(await form.picker.startSaving()?.value == false)
        #expect(batch.errorMessage == ConfirmedSave.pendingMessage)
        #expect(location("photo-42") == nil && location("photo-43") == Self.elsewhere)

        // "보내지 못한 변경"에서 앞의 것을 다시 보내면 위치가 생긴 사진이 있어 보류된다. 보류된 것은 뒤의 변경을 막지 않는다.
        await #expect(throws: LocationAddedElsewhere()) { try await repository.resend(first) }
        batch.confirmAgain()
        #expect(await form.picker.startSaving()?.value == true)
        #expect(location("photo-42") == Self.spot && location("photo-43") == Self.elsewhere, "다른 곳에서 넣은 위치는 그대로다")
        let ids = server.writeLog.compactMap { request in
            (try? JSONSerialization.jsonObject(with: request.bodyData) as? [String: Any])?["change_id"] as? String
        }
        #expect(ids.last != first && Set(ids).count == 2, "다른 본문은 새 id로 보낸다")
    }

    @Test("저장됐는데 답만 잃은 사이 한 장의 위치가 바뀌면, 무엇이 들어갔는지 몰라 더 보내지 않아야 한다")
    func lostResponseThenPartlyChanged() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let form = form(try await picked(), editor: editor)
        await form.pickMapCenter()
        #expect(await form.picker.startSaving()?.value == false)

        try await Self.addLocation(["photo-43"], in: base)
        let saved = try await base.allPhotos()
        #expect(await form.picker.startSaving()?.value == false)
        let batch = try #require(form.picker.batch)
        #expect(batch.isPartlyChanged && !batch.hasPhotosToChange && !batch.isUncertain)
        #expect(batch.errorMessage == "답을 받지 못한 사이 일부 사진의 위치가 바뀌어서 더 보내지 않았어요. 사진을 확인해 주세요")
        #expect(try await base.allPhotos() == saved)
        #expect(await repository.editCalls.count == 1, "다시 보내지 않는다")
    }

    @Test("답을 잃은 뒤 다시 읽어 보니 아무것도 들어가지 않았으면, 같은 id와 같은 값으로 한 번만 넣어야 한다")
    func lostRequestIsResentWhileEmpty() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)
        let form = form(try await picked(), editor: editor)
        await form.pickMapCenter()
        #expect(await form.picker.startSaving()?.value == false)
        #expect(await form.picker.startSaving()?.value == true)
        for id in ["photo-42", "photo-43"] { #expect(try await base.photo(id: id).location == Self.spot) }
        #expect(editor.batchChanges.count == 1 && editor.batchChanges.last?.count == 2)
    }

    @Test("접은 묶음과 RAW·JPEG 짝은 안의 사진까지 세고, 저장 직전에 그중 한 장에 위치가 생기면 멈추고 새 장 수로 다시 확인받아야 한다")
    func countsStacksAndPairs() async throws {
        var library = try MockLibrary.load()
        for i in library.photos.indices where ["photo-52", "photo-53"].contains(library.photos[i].id) {
            library.photos[i].bundleId = "bundle-film"
        }
        let base = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: base)
        let photo = { (id: Photo.ID) in try await base.photo(id: id) }
        let films = [try await photo("photo-41"), try await photo("photo-42"), try await photo("photo-43")]
        let selected = SelectedCells(cells: [
            PhotoGridCell(photo: films[0], stack: .collapsed(id: "group-films", photos: films)),
            PhotoGridCell(photo: try await photo("photo-52"), bundled: [try await photo("photo-53")]),
            PhotoGridCell(photo: try await photo("photo-32")),
        ])
        let form = BatchPlaceForm(
            photos: selected.photos, editor: editor, lookup: FixedLookup(address: Self.aewolAddress), search: { _, _ in [] }
        )
        form.search.moved(to: Self.spot)
        await form.pickMapCenter()
        let target = try #require(form.picker.batch?.target)
        #expect(target.confirmTitle == "5장 이 장소 넣기")
        #expect(target.detail == "고른 사진 6장 중 위치 없는 5장에 고른 장소(애월읍 · 제주)를 넣어요. 파일의 위치 정보는 그대로예요")

        // 묶음 안에 접혀 있던 한 장과 짝의 RAW에 다른 곳에서 위치가 생겼다.
        try await Self.addLocation(["photo-43", "photo-53"], in: base)
        #expect(await form.picker.startSaving()?.value == false)
        let batch = try #require(form.picker.batch)
        #expect(batch.errorMessage == "그 사이에 위치가 생긴 사진이 있어서 아무것도 바꾸지 않았어요. 다시 확인해 주세요")
        #expect(batch.target.confirmTitle == "3장 이 장소 넣기")
        #expect(try await photo("photo-41").location == nil)

        batch.confirmAgain()
        #expect(await form.picker.startSaving()?.value == true)
        for id in ["photo-41", "photo-42", "photo-52"] { #expect(try await photo(id).location == Self.spot) }
        for id in ["photo-43", "photo-53"] { #expect(try await photo(id).location == Self.elsewhere) }
        #expect(editor.batchChanges.last?.count == 3)
    }

    @Test("이름을 묻는 사이 권한 장소를 고르면 늦게 온 답은 버리고, 지도는 고른 장소로 가며 그래도 고른 것이 풀리지 않아야 한다")
    func suggestionWinsOverLateNaming() async throws {
        let editor = PhotoEditor(repository: base)
        let gate = Gate()
        let form = BatchPlaceForm(
            photos: try await picked(), editor: editor, lookup: GatedLookup(gate: gate, address: Self.aewolAddress),
            search: { _, _ in [] }
        )
        form.search.moved(to: Self.spot)
        let naming = Task { await form.pickMapCenter() }
        await gate.waitForCalls(1)
        #expect(form.isNaming)

        let lender = try #require(BorrowedPlace(source: try await base.photo(id: "photo-32")))
        form.pick(lender)
        #expect(!form.isNaming)
        #expect(form.search.center == lender.location && form.search.shown?.coordinate == lender.location)
        await gate.open(1)
        await naming.value
        #expect(form.picked == lender, "늦게 온 지도 이름이 나중에 고른 장소를 덮지 않는다")

        // 지도가 그 자리로 가며 멈춘 곳이 조금 달라도 고른 장소는 그대로다.
        form.search.moved(to: Coordinate(lat: lender.location.lat + 0.0001, lng: lender.location.lng))
        form.mapMoved()
        #expect(form.picked == lender)
    }

    @Test("검색 결과로 옮긴 지도가 멈추며 50m 안쪽으로 밀려도 \"이 위치 쓰기\"는 막대에 올리고, 더 멀면 올리지 않아야 한다")
    func searchResultThenUseCenter() async throws {
        let editor = PhotoEditor(repository: base)
        for (drift, picks) in [(0.0003, true), (0.003, false)] {
            let gate = Gate()
            let form = BatchPlaceForm(
                photos: try await picked(), editor: editor, lookup: GatedLookup(gate: gate, address: Self.aewolAddress),
                search: { _, _ in [] }
            )
            form.search.pick(PlaceSearch.Place(title: "애월", subtitle: nil, coordinate: Self.spot))
            let naming = Task { await form.pickMapCenter() }
            await gate.waitForCalls(1)
            form.search.moved(to: Coordinate(lat: Self.spot.lat + drift, lng: Self.spot.lng))
            await gate.open(1)
            await naming.value
            #expect((form.picked != nil) == picks, "\(drift)")
        }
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
