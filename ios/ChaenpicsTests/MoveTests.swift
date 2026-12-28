import Foundation
import Testing
import UIKit
@testable import Chaenpics

/// 사진의 폴더는 바꿀 수 있지만 다른 값은 고정이라, 목데이터의 값을 바꿔 새 사진을 만든다.
private extension MockLibrary {
    func photo(_ id: Photo.ID) throws -> Photo { try #require(photos.first { $0.id == id }) }

    func inboxPhoto(_ id: String, day: String, place: String?) throws -> Photo {
        try photo("photo-01").changing(id: id, [
            "takenAtOriginal": ISO8601DateFormatter().date(from: "\(day)T03:00:00Z")!.timeIntervalSinceReferenceDate,
            "placeName": place ?? NSNull(),
        ])
    }

    func folder(_ id: Folder.ID) throws -> Folder { try #require(folders.first { $0.id == id }) }

    /// 가짜 좌표에서 찍은 받은 편지함 사진. `at`은 UTC 시각, 찍은 곳의 시차는 `tzOffset`분이다.
    /// 장소 이름은 외국 사진처럼 짧은 이름이 도시(`region`)이고 긴 이름이 "가나동 · 도시"다. `detail`을 주면 긴 이름을 바꾼다.
    func awayPhoto(
        _ id: String, at time: String, tzOffset: Int = 540, place: Coordinate? = AwayTrip.far, region: String = "가상시",
        detail: String? = nil, from source: Photo.ID = "photo-01"
    ) throws -> Photo {
        try photo(source).changing(id: id, [
            "takenAtOriginal": ISO8601DateFormatter().date(from: time)!.timeIntervalSinceReferenceDate,
            "tzOffset": tzOffset,
            "lat": place?.lat ?? NSNull(), "lng": place?.lng ?? NSNull(),
            "placeName": region, "placeDetail": detail ?? "가나동 · \(region)",
        ])
    }
}

/// 폴더를 만들려 하면 이미 있다고 답한다. 다른 기기에서 같은 이름을 먼저 만들어 나무에만 없던 때다.
/// 나무를 다시 읽으면 `taken`이 들어온다.
@MainActor
private final class NameTakenDestinations: MoveDestinations {
    let model: FolderDetailModel
    let taken: Folder?
    private let library: MockLibrary
    private(set) var tree: FolderTree?
    var inboxId: Folder.ID? { model.inboxId }

    init(model: FolderDetailModel, library: MockLibrary, taken: Folder?) {
        self.model = model
        self.library = library
        self.taken = taken
        tree = model.tree
    }

    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder { throw PhotoRepositoryError.folderNameTaken }

    func reloadTree() async {
        guard let taken else { return }
        tree = FolderTree(folders: library.folders + [taken], photos: library.photos)
    }
}

/// 테스트에만 쓰는 가짜 좌표. 실제 집 위치가 아니다.
enum AwayTrip {
    static let home = Coordinate(lat: 10, lng: 10)
    /// 집에서 약 222km.
    static let far = Coordinate(lat: 12, lng: 10)
    /// 집에서 약 56km.
    static let near = Coordinate(lat: 10.5, lng: 10)
}

/// 어떤 사진에 어떤 폴더를 추천하는지.
struct FolderRecommendationTests {
    private let library: MockLibrary

    init() throws { library = try .load() }

    private func recommend(
        _ photos: [Photo], extraFolders: [Folder] = [], folders: [Folder]? = nil, homes: [Coordinate] = []
    ) -> FolderRecommendation? {
        FolderRecommendation(for: photos, in: FolderTree(
            folders: (folders ?? library.folders) + extraFolders, photos: library.photos
        ), homes: homes)
    }

    private func trip(_ name: String, id: Folder.ID = "trip", parentId: Folder.ID = "folder-travel") -> Folder {
        Folder(id: id, parentId: parentId, name: name, sortOrder: 9, coverPhotoId: nil, offlinePinned: false, updatedAt: .now)
    }

    /// 11월 5일과 6일(찍은 곳 기준)에 집에서 먼 곳에서 찍은 두 장.
    private func twoDaysAway() throws -> [Photo] {
        try [
            library.awayPhoto("a", at: "2026-11-05T03:00:00Z"),
            library.awayPhoto("b", at: "2026-11-06T03:00:00Z"),
        ]
    }

    @Test("모두 스크린샷이나 화면 녹화일 때만, 아카이브를 추천해야 한다")
    func capturesGoToArchive() throws {
        let screenshot = try library.photo("photo-05")
        let recording = try library.photo("photo-17").changing(id: "new", ["folderId": "folder-inbox"])
        #expect(recommend([screenshot])?.folder?.id == "folder-archive")
        #expect(recommend([screenshot])?.reason == "스크린샷이라서요")
        #expect(recommend([recording])?.reason == "화면 녹화라서요")
        #expect(recommend([screenshot, recording])?.reason == "스크린샷과 화면 녹화라서요")
        #expect(recommend([screenshot, try library.photo("photo-01")]) == nil)
        #expect(recommend([try library.photo("photo-11")]) == nil, "이미 아카이브에 있다")
        #expect(recommend([screenshot], folders: library.folders.filter { $0.id != "folder-archive" }) == nil)
        #expect(recommend([]) == nil)
    }

    @Test("달과 장소가 여행 폴더의 이름과 같을 때, 그 폴더와 찍은 날의 범위를 추천 이유로 보여줘야 한다")
    func tripNameMatches() throws {
        let photos = try ["2026-10-01", "2026-10-03"].map { try library.inboxPhoto($0, day: $0, place: "제주") }
        #expect(recommend(photos)?.folder?.id == "folder-jeju")
        #expect(recommend(photos)?.reason == "10.01–10.03, 제주에서 찍은 사진이라서요")
        #expect(recommend([try library.inboxPhoto("a", day: "2026-11-01", place: "제주")]) == nil)
        #expect(recommend([try library.inboxPhoto("a", day: "2025-10-01", place: "제주")]) == nil)
    }

    @Test("같은 날 같은 곳에서 찍은 사진이 여행 폴더에 있을 때만, 이름이 달라도 추천해야 한다")
    func knownDayAndPlace() throws {
        let aewol = try library.inboxPhoto("a", day: "2026-10-02", place: "애월")
        let seogwipo = try library.inboxPhoto("b", day: "2026-10-03", place: "서귀포")
        #expect(recommend([aewol])?.reason == "10.02, 애월에서 찍은 사진이 이미 있는 폴더라서요")
        #expect(recommend([aewol, seogwipo])?.reason == "10.02–10.03, 서귀포 외 1곳에서 찍은 사진이 이미 있는 폴더라서요")
        let jeju = try library.inboxPhoto("jeju", day: "2026-10-01", place: "제주")
        #expect(recommend([aewol, jeju])?.reason == "10.01–10.02, 애월 외 1곳에서 찍은 사진이라서요")
        // 서울은 떠나던 10월 1일에만 있다.
        #expect(recommend([try library.inboxPhoto("c", day: "2026-10-03", place: "서울")]) == nil)
        #expect(recommend([aewol, try library.inboxPhoto("d", day: "2026-10-02", place: nil)]) == nil)
        #expect(recommend([aewol, try library.photo("photo-01")]) == nil)
    }

    @Test("이미 그 여행에 든 사진이거나 맞는 여행이 둘일 때, 추천하지 않아야 한다")
    func noRecommendationInsideTrip() throws {
        let aewol = try library.inboxPhoto("a", day: "2026-10-02", place: "애월")
        #expect(recommend([try library.photo("photo-32")]) == nil, "1일차에서 바깥으로 꺼내지 않는다")
        #expect(recommend([aewol, try library.photo("photo-32")]) == nil)
        #expect(recommend([try library.photo("photo-29")]) == nil)
        #expect(recommend([aewol, try library.photo("photo-29")])?.folder?.id == "folder-jeju")

        let jeju = try library.inboxPhoto("b", day: "2026-10-02", place: "제주")
        let twin = Folder(
            id: "twin", parentId: "folder-travel", name: "2026.10 제주", sortOrder: 9, coverPhotoId: nil,
            offlinePinned: false, updatedAt: .now
        )
        #expect(recommend([jeju], extraFolders: [twin]) == nil)
    }

    @Test("모두 집에서 멀고 며칠 이어졌을 때만, 찍은 달과 시·도로 새 여행 폴더를 추천해야 한다")
    func awayTripSuggestsNewFolder() throws {
        let photos = try twoDaysAway()
        let travel = try library.folder("folder-travel")
        let found = try #require(recommend(photos, homes: [AwayTrip.home]))
        #expect(found.destination == .new(name: "2026.11 가상시", parent: travel))
        #expect(found.reason == "11.05–11.06, 집에서 먼 가상시에서 찍은 사진이라서요")
        #expect(found.folder == nil)

        #expect(recommend(photos) == nil, "집을 정하지 않았다")
        #expect(recommend(photos, folders: library.folders.filter { $0.id != "folder-travel" }, homes: [AwayTrip.home]) == nil)
    }

    @Test("한 장이라도 집 가까이거나 위치나 장소 이름이 없을 때, 여행 폴더를 추천하지 않아야 한다")
    func awayTripNeedsEveryPhoto() throws {
        let photos = try twoDaysAway()
        let near = try library.awayPhoto("near", at: "2026-11-05T05:00:00Z", place: AwayTrip.near)
        let noPlace = try library.awayPhoto("none", at: "2026-11-05T05:00:00Z", place: nil)
        let noName = try library.awayPhoto("noname", at: "2026-11-05T05:00:00Z").changing(id: "noname", ["placeDetail": NSNull()])
        let elsewhere = try library.awayPhoto("other", at: "2026-11-05T05:00:00Z", region: "다른시")
        for odd in [near, noPlace, noName, elsewhere] {
            #expect(recommend(photos + [odd], homes: [AwayTrip.home]) == nil, "\(odd.id)")
        }
        // 집이 사진 쪽에 있으면 멀지 않다.
        #expect(recommend(photos, homes: [AwayTrip.far]) == nil)
    }

    @Test("자주 가는 곳을 정했을 때, 집과 그곳 모두에서 먼 사진만 여행으로 추천해야 한다")
    func frequentPlacesCountAsHome() throws {
        let photos = try twoDaysAway()
        let travel = try library.folder("folder-travel")
        // 회사가 사진 쪽에 있으면 집에서 멀어도 여행이 아니다.
        #expect(recommend(photos, homes: [AwayTrip.home, AwayTrip.far]) == nil)
        // 집 근처의 자주 가는 곳은 사진과 멀어서 추천은 그대로다.
        #expect(recommend(photos, homes: [AwayTrip.home, AwayTrip.near])?.destination
                == .new(name: "2026.11 가상시", parent: travel))
    }

    @Test("찍은 날이 하루뿐이거나 사이에 빈 날이 있을 때, 여행 폴더를 추천하지 않아야 한다")
    func awayTripNeedsConsecutiveDays() throws {
        let fifth = try library.awayPhoto("a", at: "2026-11-05T03:00:00Z")
        let sameDay = try library.awayPhoto("b", at: "2026-11-05T09:00:00Z")
        let seventh = try library.awayPhoto("c", at: "2026-11-07T03:00:00Z")
        let sixth = try library.awayPhoto("d", at: "2026-11-06T03:00:00Z")
        #expect(recommend([fifth, sameDay], homes: [AwayTrip.home]) == nil)
        #expect(recommend([fifth, seventh], homes: [AwayTrip.home]) == nil)
        #expect(recommend([fifth, sameDay, sixth, seventh], homes: [AwayTrip.home])?.reason
            == "11.05–11.07, 집에서 먼 가상시에서 찍은 사진이라서요")
    }

    @Test("자정 무렵에 찍었을 때, 기기의 시간대가 아니라 찍은 곳의 날짜로 며칠 이어졌는지 세야 한다")
    func awayTripUsesLocalDay() throws {
        // UTC로는 둘 다 11월 5일이지만, 찍은 곳(UTC+9)에서는 5일과 6일이다.
        let morning = try library.awayPhoto("a", at: "2026-11-05T03:00:00Z")
        let night = try library.awayPhoto("b", at: "2026-11-05T15:30:00Z")
        #expect(recommend([morning, night], homes: [AwayTrip.home])?.reason == "11.05–11.06, 집에서 먼 가상시에서 찍은 사진이라서요")
        let utcMorning = try library.awayPhoto("a", at: "2026-11-05T03:00:00Z", tzOffset: 0)
        let utcNight = try library.awayPhoto("b", at: "2026-11-05T15:30:00Z", tzOffset: 0)
        #expect(recommend([utcMorning, utcNight], homes: [AwayTrip.home]) == nil)

        // 달을 넘긴 여행은 시작한 달로 이름 짓는다.
        let october = try library.awayPhoto("c", at: "2026-10-31T03:00:00Z")
        let november = try library.awayPhoto("d", at: "2026-11-01T03:00:00Z")
        #expect(recommend([october, november], homes: [AwayTrip.home])?.destination
            == .new(name: "2026.10 가상시", parent: try library.folder("folder-travel")))
    }

    @Test("한국이면 시·도로, 외국이면 동네가 있든 없든 도시로 여행 폴더 이름을 지어야 한다")
    func awayTripNamesRegion() throws {
        let travel = try library.folder("folder-travel")
        // 한국: 짧은 이름은 동네라 긴 이름 뒤쪽의 시·도를 쓴다.
        let aewol = try library.awayPhoto("a", at: "2026-11-05T03:00:00Z", region: "애월", detail: "애월읍 · 제주")
        let seogwipo = try library.awayPhoto("b", at: "2026-11-06T03:00:00Z", region: "서귀포", detail: "천지동 · 제주")
        #expect(recommend([aewol, seogwipo], homes: [AwayTrip.home])?.destination == .new(name: "2026.11 제주", parent: travel))

        // 외국: 동네가 없는 주소는 긴 이름 뒤쪽이 지방이다. 동네가 있는 사진과 섞여도 도시 하나로 본다.
        let withTown = try library.awayPhoto("c", at: "2026-11-05T03:00:00Z", region: "파리", detail: "7구 · 파리")
        let withoutTown = try library.awayPhoto("d", at: "2026-11-06T03:00:00Z", region: "파리", detail: "파리 · 일드프랑스")
        #expect(recommend([withTown, withoutTown], homes: [AwayTrip.home])?.destination == .new(name: "2026.11 파리", parent: travel))
        #expect(recommend([withoutTown, try library.awayPhoto("e", at: "2026-11-07T03:00:00Z", region: "파리", detail: "파리 · 일드프랑스")],
                          homes: [AwayTrip.home])?.reason == "11.06–11.07, 집에서 먼 파리에서 찍은 사진이라서요")

        // 외국 사진에 짧은 이름이 없으면 도시를 모른다.
        let noCity = try withoutTown.changing(id: "f", ["placeName": NSNull()])
        #expect(recommend([withTown, noCity], homes: [AwayTrip.home]) == nil)
    }

    @Test("같은 이름의 여행 폴더가 있거나 다른 여행에 이미 든 사진일 때, 새로 만들라고 하지 않아야 한다")
    func awayTripPrefersExistingFolder() throws {
        let photos = try twoDaysAway()
        // 짧은 이름이 동네라 폴더 이름과 맞지 않는 한국 사진은, 집에서 먼 여행으로 같은 이름의 폴더를 찾는다.
        let korean = try [
            library.awayPhoto("k1", at: "2026-11-05T03:00:00Z", region: "애월", detail: "애월읍 · 제주"),
            library.awayPhoto("k2", at: "2026-11-06T03:00:00Z", region: "서귀포", detail: "천지동 · 제주"),
        ]
        let found = try #require(recommend(korean, extraFolders: [trip("2026.11 제주")], homes: [AwayTrip.home]))
        #expect(found.folder?.id == "trip")
        #expect(found.reason == "11.05–11.06, 집에서 먼 제주에서 찍은 사진이라서요")
        // 짧은 이름이 폴더 이름과 같으면 집과 상관없이 기존 이름 규칙이 먼저 찾는다.
        #expect(recommend(photos, extraFolders: [trip("2026.11 가상시")], homes: [AwayTrip.home])?.folder?.id == "trip")
        // 시·도가 같아도 다른 해의 폴더나 여행 밖의 폴더는 쓰지 않는다.
        #expect(recommend(photos, extraFolders: [trip("2025.11 가상시")], homes: [AwayTrip.home])?.folder == nil)
        #expect(recommend(photos, extraFolders: [trip("2026.11 가상시", parentId: "folder-keep")], homes: [AwayTrip.home])?.folder == nil)

        // 1일차에 든 사진이 섞였으면 사람이 정해 넣은 여행이다.
        let filed = try library.awayPhoto("filed", at: "2026-11-06T05:00:00Z", from: "photo-32")
        #expect(recommend(photos + [filed], homes: [AwayTrip.home]) == nil)
        #expect(recommend([filed], homes: [AwayTrip.home]) == nil)
    }

    @Test("자정 무렵에 찍었을 때, 찍은 곳의 날짜로 여행을 찾아야 한다")
    func usesLocalDay() throws {
        let late = try library.photo("photo-01").changing(id: "late", [
            "takenAtOriginal": ISO8601DateFormatter().date(from: "2026-09-30T15:30:00Z")!.timeIntervalSinceReferenceDate,
            "placeName": "제주",
        ])
        #expect(recommend([late])?.reason == "10.01, 제주에서 찍은 사진이라서요")
    }
}

/// 고른 사진만 옮겨지고, 각자 원래 폴더로 돌아오는지.
@MainActor
struct MoveFormTests {
    private let library: MockLibrary
    private let base: MockPhotoRepository
    /// 받은 편지함 두 장, 1일차 한 장, 이미 간직에 있는 한 장.
    private let pickedIds: Set<Photo.ID> = ["photo-01", "photo-02", "photo-40", "photo-55"]

    init() throws {
        library = try .load()
        base = MockPhotoRepository(library: library)
    }

    private struct Screen {
        let form: MoveForm
        let model: FolderDetailModel
        let editor: PhotoEditor
    }

    private func open(
        _ ids: Set<Photo.ID>, in repository: (any PhotoRepository)? = nil, from folderId: Folder.ID = "folder-inbox"
    ) async -> Screen {
        let repository = repository ?? base
        let editor = PhotoEditor(repository: repository)
        let model = FolderDetailModel(folderId: folderId, repository: repository, editor: editor)
        await model.loader.load()
        let photos = library.photos.filter { ids.contains($0.id) }
        return Screen(form: MoveForm(photos: photos, model: model, editor: editor), model: model, editor: editor)
    }

    private func folderIds(of ids: Set<Photo.ID>) async throws -> [Photo.ID: Folder.ID] {
        Dictionary(uniqueKeysWithValues: try await base.allPhotos().filter { ids.contains($0.id) }.map { ($0.id, $0.folderId) })
    }

    @Test("여러 폴더의 사진을 옮겼다가 되돌렸을 때, 고른 사진만 새 폴더에만 있다가 각자 원래 폴더로 돌아와야 한다")
    func movesAndRestores() async throws {
        let before = try await base.allPhotos()
        let screen = await open(pickedIds)
        let home = FolderHomeModel(repository: base, editor: screen.editor).loader
        await home.load()
        let info = PhotoLibrary.loader(repository: base, editor: screen.editor)
        await info.load()

        #expect(screen.form.title == "4장 옮기기" && screen.form.origin == "지금: 폴더 3곳")
        screen.form.toggle(try library.folder("folder-keep"))
        let target = try #require(screen.form.batch?.target)
        #expect(target.detail == "고른 사진 4장 중 3장을 간직 폴더로 옮겨요. 1장은 이미 그 폴더에 있어요")
        #expect(target.confirmTitle == "3장 옮기기")
        #expect(await screen.form.move())

        for (old, new) in zip(before, try await base.allPhotos()) {
            var expected = old
            if pickedIds.contains(old.id) { expected.folderId = "folder-keep" }
            #expect(new == expected)
        }
        #expect(try await base.photos(in: "folder-inbox").count == 8)
        #expect(try await base.photos(in: "folder-keep").count == 9)
        #expect(try await base.photos(in: "folder-jeju-day1").count == 11)
        screen.model.loader.applySavedEdits()
        home.applySavedEdits()
        info.applySavedEdits()
        #expect(screen.model.loader.value?.photoCount == 8)
        #expect(home.value?.photoCount == 60 && home.value?.inboxPhotoCount == 8)
        #expect(home.value?.cards.first { $0.id == "folder-keep" }?.photoCount == 9)
        #expect(info.value?.info(of: "photo-40")?.folderPath == ["간직"])

        // 원래 있던 사진은 기록에 없어서, 나중에 옮겨도 되돌리기를 막지 않는다.
        _ = try await base.editPhotos(["photo-55": PhotoEdits(folderId: "folder-blog")], confirmedCount: nil)
        let change = try #require(screen.editor.batchChanges.last)
        #expect(change.count == 3 && change.summary == "사진 3장을 간직 폴더로 옮겼어요")
        #expect(change.undoDetail == "사진 3장을 모두 원래 있던 폴더로 되돌려요")
        try await screen.editor.undo(change)
        for (old, new) in zip(before, try await base.allPhotos()) where old.id != "photo-55" { #expect(new == old) }
        screen.model.loader.applySavedEdits()
        info.applySavedEdits()
        #expect(screen.model.loader.value?.photoCount == 10)
        #expect(info.value?.info(of: "photo-40")?.folderPath == ["여행", "2026.10 제주", "1일차"])
    }

    @Test("옮겼다가 되돌렸을 때, 사진이 나가고 들어온 폴더의 수정 시각만 바뀌어야 한다")
    func touchesOnlyInvolvedFolders() async throws {
        let before = try await base.folders()
        let change = try await base.editPhotos(
            ["photo-01": PhotoEdits(folderId: "folder-keep")], confirmedCount: nil
        )
        func touched(since folders: [Folder]) async throws -> Set<Folder.ID> {
            Set(zip(folders, try await base.folders()).filter { $0.updatedAt != $1.updatedAt }.map(\.0.id))
        }
        #expect(try await touched(since: before) == ["folder-inbox", "folder-keep"])
        let moved = try await base.folders()
        _ = try await base.undoChange(id: try #require(change.id), confirmedCount: nil)
        #expect(try await touched(since: moved) == ["folder-inbox", "folder-keep"])
        await #expect(throws: PhotoRepositoryError.folderNotFound("none")) {
            try await base.editPhotos(["photo-01": PhotoEdits(folderId: "none")], confirmedCount: nil)
        }
    }

    @Test("고른 사진이 모두 한 폴더에 있을 때, 그 지금 폴더를 골라도 고르지 않았을 때처럼 옮기기 막대가 없고 옮기지 않아야 한다")
    func nothingToMove() async throws {
        let repository = ScriptedRepository(base: base)
        let screen = await open(["photo-55", "photo-56"], in: repository, from: "folder-keep")
        #expect(screen.form.origin == "지금: 간직" && screen.form.currentFolderId == "folder-keep")
        screen.form.toggle(try library.folder("folder-keep"))
        #expect(screen.form.destination?.id == "folder-keep" && !screen.form.showsMoveBar, "0장 옮기기 버튼을 두지 않는다")
        #expect(screen.form.batch?.hasPhotosToChange == false && !screen.form.canMove)
        #expect(await screen.form.move() == false)
        #expect(await repository.editCalls.count == 0)
    }

    @Test("옮긴 뒤 한 장을 또 옮겼을 때, 하나도 되돌리지 않고 그 사진을 알려야 한다")
    func laterMoveStopsUndo() async throws {
        let screen = await open(pickedIds)
        screen.form.toggle(try library.folder("folder-keep"))
        #expect(await screen.form.move())
        _ = try await base.editPhotos(["photo-40": PhotoEdits(folderId: "folder-blog")], confirmedCount: nil)
        let before = try await base.allPhotos()
        let change = try #require(screen.editor.batchChanges.last)

        let undo = UndoForm(laterChange: change.laterChange)
        #expect(await undo.undo(with: { try await screen.editor.undo(change) }, fileName: { change.fileNames[$0] }) == false)
        #expect(undo.errorMessage == "그 뒤에 다른 폴더로 또 옮긴 사진이 1장 있어 하나도 되돌리지 않았어요\n\(try library.photo("photo-40").fileName)")
        #expect(try await base.allPhotos() == before)
        #expect(screen.editor.batchChanges == [change])
    }

    @Test("고르는 사이에 한 장이 다른 폴더로 옮겨졌을 때, 아무것도 옮기지 않고 다시 보낼 수 없게 알리며 다시 고르면 새 값으로 세야 한다")
    func changedFolderNeedsNewConfirmation() async throws {
        let screen = await open(pickedIds)
        screen.form.toggle(try library.folder("folder-keep"))
        // 옮길 장 수는 그대로지만 되돌아갈 폴더가 사용자가 본 것과 다르다.
        _ = try await base.editPhotos(["photo-01": PhotoEdits(folderId: "folder-blog")], confirmedCount: nil)
        let before = try await base.allPhotos()
        #expect(await screen.form.move() == false)
        let sender = screen.editor.batchSender
        let failure = try #require(sender.failures.first)
        #expect(failure.failureMessage == "그사이 사진이 바뀌어 아무것도 옮기지 않았어요")
        #expect(!sender.canRetry(failure), "누를 때 본 사진과 달라 같은 것을 다시 보내지 않는다")
        #expect(await screen.form.move() == false, "넘긴 시트는 닫히는 중이라 또 보내지 않는다")
        #expect(try await base.allPhotos() == before)

        // 다시 고르면 방금 서버에서 읽은 값으로 센다.
        screen.model.loader.applySavedEdits()
        let again = MoveForm(photos: try await base.allPhotos().filter { pickedIds.contains($0.id) }, model: screen.model, editor: screen.editor)
        again.toggle(try library.folder("folder-blog"))
        #expect(again.batch?.target.detail == "고른 사진 4장 중 3장을 블로그 대기 폴더로 옮겨요. 1장은 이미 그 폴더에 있어요")
        #expect(await again.move())
        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        #expect(try await base.allPhotos() == before)
    }

    @Test("고르는 사이에 한 장이 휴지통으로 갔을 때, 제목과 다른 폴더의 장 수에서도 빠져야 한다")
    func trashedPhotoLeavesForm() async throws {
        let screen = await open(pickedIds)
        screen.form.toggle(try library.folder("folder-keep"))
        _ = try await base.trashPhotos(["photo-01"], confirmedCount: nil, changeId: "other")
        #expect(await screen.form.move() == false)
        #expect(screen.editor.batchSender.failures.first?.failureMessage == "그사이 사진이 바뀌어 아무것도 옮기지 않았어요")
        let again = MoveForm(
            photos: try await base.allPhotos().filter { pickedIds.contains($0.id) }, model: screen.model, editor: screen.editor
        )
        #expect(again.title == "3장 옮기기")
        again.toggle(try library.folder("folder-keep"))
        #expect(again.batch?.target.confirmTitle == "2장 옮기기")
        #expect(await again.move())
        #expect(try await folderIds(of: pickedIds) == ["photo-02": "folder-keep", "photo-40": "folder-keep", "photo-55": "folder-keep"])
        #expect(try await base.photo(id: "photo-01").folderId == "folder-inbox")
    }

    @Test("옮기는 중이거나 옮긴 뒤에 다른 폴더나 추천 폴더를 눌렀을 때, 처음 고른 폴더로 한 번만 옮겨야 한다", .timeLimit(.minutes(1)))
    func movesOnce() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let screen = await open(["photo-05"], in: repository)
        #expect(screen.form.recommendation?.folder?.id == "folder-archive")
        screen.form.toggle(try library.folder("folder-keep"))
        let moving = Task { await screen.form.move() }
        await repository.editGate.waitForCalls(1)
        for _ in 0..<2 {
            screen.form.toggle(try library.folder("folder-blog"))
            #expect(await screen.form.move() == false)
            #expect(await screen.form.moveToRecommended() == false)
            #expect(!screen.form.canCreateFolder)
            await repository.editGate.open(1)
            #expect(await moving.value)
        }
        #expect(await repository.editCalls.count == 1)
        #expect(try await base.photo(id: "photo-05").folderId == "folder-keep")
        #expect(screen.editor.batchChanges.count == 1)
    }

    @Test("옮기기 전에 다시 읽지 못했을 때, 사진은 제자리에 돌아오고 알림의 다시 시도로 같은 폴더에 옮겨야 한다")
    func failureCanRetry() async throws {
        let base = MockPhotoRepository(library: library, trouble: .init(readsBeforeFailure: 1, failedReadCount: 1))
        let screen = await open(["photo-01"], in: base)
        screen.form.toggle(try library.folder("folder-keep"))
        #expect(await screen.form.move() == false)
        let sender = screen.editor.batchSender
        let failure = try #require(sender.failures.first)
        #expect(sender.canRetry(failure) && !failure.form.isUncertain, "보내기 전에 멈춰 서버는 그대로다")
        #expect(sender.hiddenIds(shownEditCount: screen.model.loader.appliedEditCount).isEmpty, "사진이 그리드에 돌아온다")
        #expect(try await base.photo(id: "photo-01").folderId == "folder-inbox")

        sender.retry(failure)
        #expect(await failure.form.sent())
        #expect(try await base.photo(id: "photo-01").folderId == "folder-keep")
        #expect(screen.editor.batchChanges.map(\.count) == [1])
    }

    /// 화면이 다시 그려지기 전에 두 버튼을 이어 누른다. 간직을 고른 시트고, `adding`이면 새 폴더 이름을 적고 있다.
    private func pressTogether(
        _ first: String, _ second: String, adding: Bool = false
    ) async throws -> (form: MoveForm, calls: Int) {
        let repository = ScriptedRepository(base: base)
        let opened = await open(["photo-01", "photo-02"], in: repository)
        opened.form.toggle(try library.folder("folder-keep"))
        if adding {
            opened.form.startAddingFolder()
            opened.form.newFolder.name = "연사"
        }
        let screen = try HostedScreen(MoveSheet(form: opened.form) {})
        try await screen.find(first)
        // 두 버튼이 접근성 나무에 같이 들어온 뒤에 누른다. 하나만 기다리면 다른 하나가 늦게 들어와 못 찾을 수 있다.
        try await screen.find(second)
        try await waitUntil { screen.element(first)?.isEnabled == true }
        let buttons = try [first, second].map { label in
            try #require(screen.elements.first { $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button) })
        }
        #expect(buttons.allSatisfy { !$0.accessibilityTraits.contains(.notEnabled) })
        #expect(buttons[0].accessibilityActivate())
        // 첫 버튼이 바로 잠가서 눌리지 않을 수 있다. 눌렸는지가 아니라 결과를 본다.
        _ = buttons[1].accessibilityActivate()
        // 눌러서 시작한 일이 모두 끝날 때까지 기다린다.
        try await Task.sleep(for: .milliseconds(100))
        try await waitUntil { !opened.form.isSaving }
        await opened.editor.batchSender.untilIdle()
        return (opened.form, await repository.editCalls.count)
    }

    @Test("옮기기와 다른 버튼을 같은 순간에 눌렀을 때, 누를 때 고른 폴더로 한 번만 옮기고 새 폴더 칸을 열지 않아야 한다",
          arguments: ["블로그 대기, 9장", "간직, 6장", "새 폴더"])
    func pressLocksMove(other: String) async throws {
        let result = try await pressTogether("간직으로 2장 옮기기", other)
        #expect(try await folderIds(of: ["photo-01", "photo-02"]) == ["photo-01": "folder-keep", "photo-02": "folder-keep"])
        #expect(result.calls == 1 && result.form.destination?.id == "folder-keep")
        #expect(!result.form.isAddingFolder)
    }

    @Test("만들기와 다른 폴더를 같은 순간에 눌렀을 때, 누를 때 고른 폴더 안에 만들고 사진은 옮기지 않아야 한다")
    func pressLocksCreation() async throws {
        let result = try await pressTogether("만들기", "블로그 대기, 9장", adding: true)
        #expect(try await base.folders().filter { $0.name == "연사" }.map(\.parentId) == ["folder-keep"])
        #expect(result.form.destination?.name == "연사" && result.form.canPick && result.form.canMove)
        #expect(result.calls == 0)
        #expect(try await folderIds(of: ["photo-01"]) == ["photo-01": "folder-inbox"])
    }

    @Test("옮겼는데 응답만 받지 못했을 때, 다시 물어 들어간 것을 알면 같은 변경으로 기록을 받아 한 번만 옮겨지고 되돌릴 수 있어야 한다")
    func lostResponseIsNotSuccess() async throws {
        let before = try await base.allPhotos()
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let screen = await open(pickedIds, in: repository)
        screen.form.toggle(try library.folder("folder-keep"))
        #expect(await screen.form.move())
        let sender = screen.editor.batchSender
        #expect(sender.failures.isEmpty && screen.editor.batchChanges.map(\.count) == [3])
        screen.model.loader.applySavedEdits()
        #expect(screen.model.loader.value?.items.contains { $0.photo.id == "photo-01" } == false)
        #expect(sender.hiddenIds(shownEditCount: screen.model.loader.appliedEditCount).isEmpty)
        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        #expect(try await base.allPhotos() == before)
    }

    @Test("새 폴더는 만들었는데 옮기지 못했을 때, 사진은 그대로고 다시 누르면 폴더를 또 만들지 않고 그 폴더로 옮겨야 한다")
    func createdFolderSurvivesFailedMove() async throws {
        let before = try await base.allPhotos()
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .fail : .normal })
        let screen = await open(["photo-01", "photo-02"], in: repository)
        screen.form.toggle(try library.folder("folder-travel"))
        screen.form.startAddingFolder()
        #expect(screen.form.newFolderParent?.id == "folder-travel")
        #expect(screen.form.newFolderSlot?.after == "folder-travel" && screen.form.newFolderSlot?.depth == 1)
        screen.form.newFolder.name = " 2026.12 부산 "
        #expect(await screen.form.newFolder.save(with: screen.form.createFolder))
        let created = try #require(screen.form.destination)
        #expect(created.name == "2026.12 부산" && created.parentId == "folder-travel")
        #expect(!screen.form.isAddingFolder && screen.form.showsMoveBar, "만들면 칸을 닫고 만든 폴더로 옮기기 버튼을 보인다")
        #expect(screen.form.rows.first { $0.id == created.id } == .init(folder: created, depth: 1, photoCount: 0, isExpanded: nil))
        #expect(try await base.allPhotos() == before, "만들기만으로 사진이 옮겨지지 않는다")

        #expect(await screen.form.move() == false)
        #expect(try await base.allPhotos() == before)
        let failure = try #require(screen.editor.batchSender.failures.first)
        screen.editor.batchSender.retry(failure)
        #expect(await failure.form.sent())
        #expect(try await base.folders().filter { $0.name == "2026.12 부산" }.count == 1)
        #expect(Set(try await base.photos(in: created.id).map(\.id)) == ["photo-01", "photo-02"])
        // 되돌려도 만든 폴더는 남는다.
        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        #expect(try await base.allPhotos() == before)
        #expect(try await base.folders().contains { $0.id == created.id })
    }

    @Test("같은 위치에 같은 이름이 있을 때 만들지 않고, 받은 편지함을 골랐거나 고른 것이 없을 때 맨 위에 만들어야 한다")
    func blocksTakenNames() async throws {
        let screen = await open(["photo-55"], from: "folder-keep")
        screen.form.toggle(try library.folder("folder-jeju"))
        screen.form.newFolder.name = "1일차 "
        #expect(await screen.form.newFolder.save(with: screen.form.createFolder) == false)
        #expect(screen.form.newFolder.errorMessage == "이미 있는 폴더예요")
        #expect(screen.form.destination?.id == "folder-jeju" && screen.form.canPick)

        screen.form.toggle(try library.folder("folder-inbox"))
        // 받은 편지함에는 하위 폴더를 두지 않아서 맨 위에 만든다.
        #expect(screen.form.canCreateFolder && screen.form.newFolderParent == nil && screen.form.newFolderSlot.map { $0.after == nil } == true)

        screen.form.toggle(try library.folder("folder-inbox"))
        #expect(screen.form.destination == nil && screen.form.newFolderParent == nil)
        screen.form.newFolder.name = "1일차"
        #expect(await screen.form.newFolder.save(with: screen.form.createFolder))
        #expect(screen.form.destination?.parentId == nil)
    }

    @Test("새 폴더 칸을 열었을 때, 옮기기 버튼을 숨기고 고른 폴더 아래 자리에 열며, 빈 채로 닫으면 버튼이 돌아와야 한다")
    func addingFolderHidesMove() async throws {
        let screen = await open(["photo-01", "photo-02"])
        screen.form.toggle(try library.folder("folder-blog"))
        #expect(screen.form.showsMoveBar && screen.form.destinationLead == "블로그 대기로")
        #expect(screen.form.batch?.target.isPlainChange == true, "모두 옮겨지면 버튼의 장 수가 곧 확인이라 문장을 두지 않는다")
        screen.form.startAddingFolder()
        #expect(screen.form.isAddingFolder && !screen.form.showsMoveBar)
        #expect(screen.form.newFolderSlot?.after == "folder-blog" && screen.form.newFolderSlot?.depth == 1)
        screen.form.stopAddingFolder()
        #expect(!screen.form.isAddingFolder && screen.form.showsMoveBar)

        let mixed = await open(pickedIds)
        mixed.form.toggle(try library.folder("folder-keep"))
        #expect(mixed.form.batch?.target.isPlainChange == false, "이미 간직에 있는 한 장은 빠지니 문장으로 알린다")
        #expect(mixed.form.destinationLead == "간직으로" && mixed.form.currentFolderId == nil)
    }

    @Test("지금 폴더를 골랐을 때, 그 안에 새 폴더를 만들 수 있고 만든 폴더로는 옮길 수 있어야 한다")
    func createsInsideCurrentFolder() async throws {
        let screen = await open(["photo-55", "photo-56"], from: "folder-keep")
        screen.form.toggle(try library.folder("folder-keep"))
        screen.form.startAddingFolder()
        #expect(screen.form.showsNewFolder && screen.form.newFolderSlot?.after == "folder-keep")
        screen.form.newFolder.name = "연사"
        #expect(await screen.form.newFolder.save(with: screen.form.createFolder))
        #expect(screen.form.destination?.name == "연사" && screen.form.destination?.parentId == "folder-keep")
        #expect(screen.form.canMove && screen.form.showsMoveBar)
        #expect(await screen.form.move())
    }

    @Test("고른 폴더의 윗폴더가 접혀 있을 때, 칸을 열면 길을 펼쳐 고른 폴더 바로 아래에 놓고, 연 채 윗폴더를 접으면 칸을 닫고 이름은 남아야 한다")
    func newFolderSlotFollowsParent() async throws {
        let screen = await open(["photo-01"])
        screen.form.toggleExpansion(of: try library.folder("folder-travel"))
        screen.form.toggle(try library.folder("folder-jeju"))
        screen.form.toggleExpansion(of: try library.folder("folder-travel"))
        #expect(!screen.form.rows.contains { $0.id == "folder-jeju" })
        screen.form.startAddingFolder()
        #expect(screen.form.newFolderSlot?.after == "folder-jeju" && screen.form.newFolderSlot?.depth == 2)
        screen.form.newFolder.name = "1일차 오후"
        // 고른 폴더 자신을 접으면 그 줄은 남아 칸도 남는다.
        screen.form.toggleExpansion(of: try library.folder("folder-jeju"))
        #expect(screen.form.showsNewFolder)
        screen.form.toggleExpansion(of: try library.folder("folder-travel"))
        #expect(!screen.form.isAddingFolder && !screen.form.showsNewFolder && screen.form.showsMoveBar)
        #expect(screen.form.newFolder.name == "1일차 오후")
        screen.form.startAddingFolder()
        #expect(screen.form.newFolderSlot?.after == "folder-jeju" && screen.form.newFolder.name == "1일차 오후")
    }

    @Test("이름을 쓰다가 다른 줄을 누르거나 닫았을 때, 칸을 닫고 누른 줄을 고르며 이름은 남아야 한다")
    func leavingNewFolderKeepsName() async throws {
        let screen = await open(["photo-01"])
        screen.form.toggle(try library.folder("folder-keep"))
        screen.form.startAddingFolder()
        screen.form.newFolder.name = "연사"
        screen.form.toggle(try library.folder("folder-blog"))
        #expect(!screen.form.isAddingFolder && screen.form.destination?.id == "folder-blog" && screen.form.showsMoveBar)
        #expect(screen.form.newFolder.name == "연사")
        screen.form.startAddingFolder()
        screen.form.stopAddingFolder()
        #expect(!screen.form.isAddingFolder && screen.form.newFolder.name == "연사")
    }

    @Test("칸을 연 채 추천 폴더로 옮기다 답을 받지 못했을 때, 시트는 닫고 서버에 물어 안 들어갔으면 다시 보내고 들어갔으면 기록을 받아야 한다",
          arguments: [ScriptedRepository.Step.fail, .succeedThenFail])
    func recommendedFailureShowsNotice(step: ScriptedRepository.Step) async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? step : .normal })
        let screen = await open(["photo-05"], in: repository)
        #expect(screen.form.recommendation?.folder?.id == "folder-archive")
        screen.form.startAddingFolder()
        screen.form.newFolder.name = "캡처"
        #expect(await screen.form.startMovingToRecommended()?.value == true, "넘기면 시트는 기다리지 않고 닫는다")
        #expect(!screen.form.isAddingFolder && !screen.form.canPick)
        let sender = screen.editor.batchSender
        if step == .fail {
            #expect(await screen.form.batch?.sent() == false)
            let failure = try #require(sender.failures.first)
            #expect(failure.failureMessage == "사진 1장을 옮기지 못했어요" && sender.canRetry(failure), "다시 물어 안 들어간 것을 알았다")
            screen.model.loader.applySavedEdits()
            #expect(screen.model.loader.value?.items.contains { $0.photo.id == "photo-05" } == true)
            sender.retry(failure)
            #expect(await failure.form.sent())
        } else {
            #expect(await screen.form.batch?.sent() == true, "들어간 것을 알아 기록을 받는다")
        }
        #expect(try await base.photo(id: "photo-05").folderId == "folder-archive")
        #expect(screen.editor.batchChanges.count == 1)
    }

    @Test("폴더 이름 뒤에 붙을 때, 받침에 맞게 로나 으로가 붙어야 한다",
          arguments: [("블로그 대기", "로"), ("간직", "으로"), ("서울", "로"), ("2026.10 제주", "로"), ("1일차", "로"),
                      ("2026", "으로"), ("13", "으로"), ("7", "로"), ("London", "으로"), ("Tokyo", "로"), ("", "로")])
    func directionParticle(name: String, particle: String) {
        #expect(name.directionParticle == particle)
    }

    @Test("폴더 나무를 펼치고 접었을 때, 하위 폴더와 하위까지 합친 장 수가 나오고 추천 폴더는 처음부터 펼쳐져 있어야 한다")
    func treeRows() async throws {
        let screen = await open(["photo-01"])
        #expect(screen.form.rows.map(\.folder.name) == ["받은 편지함", "아카이브", "블로그 대기", "여행", "간직"])
        #expect(screen.form.rows.map(\.photoCount) == [10, 8, 9, 27, 6])
        #expect(screen.form.currentFolderId == "folder-inbox", "지금 폴더는 흐리게 두고 고르지 못한다")
        screen.form.toggle(try library.folder("folder-inbox"))
        #expect(screen.form.destination?.id == "folder-inbox" && screen.form.newFolderParent == nil, "받은 편지함 안에는 만들지 않는다")
        screen.form.toggle(try library.folder("folder-inbox"))
        screen.form.toggleExpansion(of: try library.folder("folder-travel"))
        screen.form.toggleExpansion(of: try library.folder("folder-jeju"))
        #expect(screen.form.rows.map(\.depth) == [0, 0, 0, 0, 1, 2, 2, 0])
        #expect(screen.form.rows.map(\.photoCount) == [10, 8, 9, 27, 27, 12, 11, 6])
        screen.form.toggleExpansion(of: try library.folder("folder-travel"))
        #expect(screen.form.rows.count == 5)
        #expect(!screen.form.showsMoveBar && screen.form.recommendation == nil)

        let mixed = await open(["photo-01", "photo-55"])
        #expect(mixed.form.rows.first?.folder.id == "folder-inbox")

        let trip = try library.inboxPhoto("trip", day: "2026-10-02", place: "애월")
        let recommended = MoveForm(photos: [trip], model: screen.model, editor: screen.editor)
        #expect(recommended.recommendedPath == "여행 / 2026.10 제주")
        #expect(recommended.rows.map(\.folder.name) == ["받은 편지함", "아카이브", "블로그 대기", "여행", "2026.10 제주", "1일차", "2일차", "간직"])
        #expect(recommended.destination?.id == "folder-jeju" && !recommended.showsMoveBar)
    }

    @Test("집에서 먼 여행을 새 폴더로 추천받아 눌렀을 때, 여행 안에 그 폴더를 만들고 고른 사진만 옮겨야 한다")
    func movesToNewTripFolder() async throws {
        var changed = library
        let away = try [
            library.awayPhoto("photo-01", at: "2026-11-05T03:00:00Z"),
            library.awayPhoto("photo-03", at: "2026-11-06T03:00:00Z", from: "photo-03"),
        ]
        changed.photos = changed.photos.map { photo in away.first { $0.id == photo.id } ?? photo }
        let repository = MockPhotoRepository(library: changed)
        let editor = PhotoEditor(repository: repository)
        let model = FolderDetailModel(folderId: "folder-inbox", repository: repository, editor: editor)
        await model.loader.load()

        #expect(MoveForm(photos: away, model: model, editor: editor).recommendation == nil, "집을 정하지 않았다")
        let form = MoveForm(photos: away, model: model, editor: editor, homes: [AwayTrip.home])
        #expect(form.recommendedPath == "여행 / 2026.11 가상시")
        #expect(form.recommendedButtonTitle == "2장 새 폴더로 옮기기")
        #expect(form.destination == nil && !form.showsMoveBar && form.canMoveToRecommended)
        #expect(form.rows.map(\.folder.name).contains("2026.10 제주"), "만들 자리인 여행을 펼쳐 둔다")

        #expect(await form.moveToRecommended())
        let created = try #require(try await repository.folders().first { $0.name == "2026.11 가상시" })
        #expect(created.parentId == "folder-travel")
        #expect(Set(try await repository.photos(in: created.id).map(\.id)) == ["photo-01", "photo-03"])
        #expect(try await repository.photos(in: "folder-inbox").count == 8)
        #expect(form.recommendation?.folder?.id == created.id, "다시 열면 만든 폴더를 가리킨다")
    }

    @Test("새 여행 폴더를 만들지 못했을 때, 사진은 그대로 두고 이유를 보여줘야 한다")
    func newTripFolderFails() async throws {
        let away = try [
            library.awayPhoto("photo-01", at: "2026-11-05T03:00:00Z"),
            library.awayPhoto("photo-03", at: "2026-11-06T03:00:00Z", from: "photo-03"),
        ]
        let screen = await open([])
        let form = MoveForm(
            photos: away, model: NameTakenDestinations(model: screen.model, library: library, taken: nil), editor: screen.editor, homes: [AwayTrip.home]
        )
        #expect(await form.moveToRecommended() == false)
        #expect(form.recommendedFolder.errorMessage == "이미 있는 폴더예요")
        #expect(form.destination == nil && form.canMoveToRecommended)
        #expect(try await base.photos(in: "folder-inbox").count == 10)
    }

    @Test("같은 이름의 여행 폴더가 나무에만 없었을 때, 다시 읽은 뒤 추천이 그 폴더를 가리켜야 한다")
    func newTripFolderTakenElsewhere() async throws {
        let away = try [
            library.awayPhoto("photo-01", at: "2026-11-05T03:00:00Z"),
            library.awayPhoto("photo-03", at: "2026-11-06T03:00:00Z", from: "photo-03"),
        ]
        let screen = await open([])
        let elsewhere = Folder(
            id: "elsewhere", parentId: "folder-travel", name: "2026.11 가상시", sortOrder: 9, coverPhotoId: nil,
            offlinePinned: false, updatedAt: .now
        )
        let form = MoveForm(
            photos: away, model: NameTakenDestinations(model: screen.model, library: library, taken: elsewhere), editor: screen.editor,
            homes: [AwayTrip.home]
        )
        #expect(await form.moveToRecommended() == false)
        #expect(form.recommendedFolder.errorMessage == "이미 있는 폴더예요")
        #expect(form.recommendation?.folder?.id == "elsewhere")
        #expect(form.recommendedButtonTitle == "2장 여기로 옮기기")
    }

    @Test("새 여행 폴더는 만들었는데 옮기기가 실패했을 때, 폴더는 하나만 남고 다시 시도하면 그 폴더로 옮기기만 해야 한다")
    func newTripFolderMoveFails() async throws {
        var changed = library
        let away = try [
            library.awayPhoto("photo-01", at: "2026-11-05T03:00:00Z"),
            library.awayPhoto("photo-03", at: "2026-11-06T03:00:00Z", from: "photo-03"),
        ]
        changed.photos = changed.photos.map { photo in away.first { $0.id == photo.id } ?? photo }
        let stored = MockPhotoRepository(library: changed)
        let repository = ScriptedRepository(base: stored, editStep: { $0 == 1 ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)
        let model = FolderDetailModel(folderId: "folder-inbox", repository: repository, editor: editor)
        await model.loader.load()
        let form = MoveForm(photos: away, model: model, editor: editor, homes: [AwayTrip.home])

        #expect(await form.moveToRecommended() == false)
        let created = try await stored.folders().filter { $0.name == "2026.11 가상시" }
        #expect(created.count == 1)
        let folder = try #require(created.first)
        #expect(try await stored.photos(in: folder.id).isEmpty)
        #expect(form.recommendation?.folder?.id == folder.id && form.destination?.id == folder.id)
        #expect(form.recommendedButtonTitle == "2장 여기로 옮기기")

        let failure = try #require(editor.batchSender.failures.first)
        editor.batchSender.retry(failure)
        #expect(await failure.form.sent())
        #expect(try await stored.folders().filter { $0.name == "2026.11 가상시" }.count == 1)
        #expect(Set(try await stored.photos(in: folder.id).map(\.id)) == ["photo-01", "photo-03"])
    }
}
