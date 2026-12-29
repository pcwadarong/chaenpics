import Foundation
import Testing
@testable import Chaenpics

struct TakenDateTests {
    private let photos: [Photo.ID: Photo]

    init() throws {
        photos = Dictionary(uniqueKeysWithValues: try MockLibrary.load().photos.map { ($0.id, $0) })
    }

    @Test("날짜만 골랐을 때, 찍은 곳의 시각은 그대로이고 날짜만 바뀌어야 한다", arguments: [
        // 한국 2026.12.14 23:58. UTC로는 같은 날 14:58이다.
        ("photo-06", "2026-12-01", "2026-12-01T14:58:00Z"),
        // 한국 2026.12.15 08:20. UTC로는 전날이라, UTC의 날짜로 계산하면 하루 어긋난다.
        ("photo-05", "2026-12-01", "2026-11-30T23:20:00Z"),
        // 파리 2026.05.14 22:15.
        ("photo-57", "2027-01-01", "2027-01-01T20:15:00Z"),
        ("photo-57", "2024-02-29", "2024-02-29T20:15:00Z"),
        // 바꾼 날짜가 이미 있으면 파일의 시각이 아니라 지금 보이는 15:00을 유지한다.
        ("photo-40", "2026-10-05", "2026-10-05T06:00:00Z"),
    ])
    func movesOnlyDay(id: Photo.ID, day: String, expected: String) throws {
        var photo = try #require(photos[id])
        let time = Self.localTime(of: photo)
        let moved = photo.takenAtMoved(to: try Date("\(day)T00:00:00Z", strategy: .iso8601))

        #expect(moved == .set(try Date(expected, strategy: .iso8601)))
        photo.apply(PhotoEdits(takenAtOverride: moved))
        #expect(photo.localDay(of: photo.takenAt) == day)
        #expect(Self.localTime(of: photo) == time)
    }

    @Test("하루의 어느 시각을 골라도, 같은 날짜로 바뀌어야 한다")
    func ignoresPickedTime() throws {
        let photo = try #require(photos["photo-05"])
        let start = try Date("2026-12-01T00:00:00Z", strategy: .iso8601)
        let end = try Date("2026-12-01T23:59:59Z", strategy: .iso8601)

        #expect(photo.takenAtMoved(to: start) == photo.takenAtMoved(to: end))
    }

    @Test("파일의 날짜와 시각으로 돌아가게 골랐을 때, 바꾼 값을 남기지 않아야 한다")
    func sameAsOriginalClears() throws {
        var photo = try #require(photos["photo-05"])
        photo.apply(PhotoEdits(takenAtOverride: photo.takenAtMoved(to: try Date("2026-12-01T00:00:00Z", strategy: .iso8601))))
        #expect(photo.takenAtOverride != nil)

        #expect(photo.takenAtMoved(to: try Date("2026-12-15T00:00:00Z", strategy: .iso8601)) == .clear)
    }

    private static func localTime(of photo: Photo) -> TimeInterval {
        photo.localClock.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400)
    }
}

@MainActor
struct TakenDateFormTests {
    private let photo: Photo

    init() throws {
        photo = try #require(try MockLibrary.load().photos.first { $0.id == "photo-40" })
    }

    @Test("저장에 실패했을 때, 고른 날짜는 남고 이유를 알리며 그대로 다시 저장할 수 있어야 한다")
    func failureKeepsDay() async throws {
        let form = TakenDateForm(photo: photo)
        #expect(!form.canSave)
        let day = try Date("2026-10-05T00:00:00Z", strategy: .iso8601)
        form.day = day

        #expect(await form.save { _ in throw URLError(.timedOut) } == false)
        #expect(form.day == day)
        #expect(form.errorMessage == "날짜를 바꾸지 못했어요. 다시 시도해 주세요")
        #expect(form.canSave)

        var stored: [PhotoEdits.Override<Date>] = []
        #expect(await form.save { stored.append($0) })
        #expect(stored == [.set(try Date("2026-10-05T06:00:00Z", strategy: .iso8601))])
        #expect(form.errorMessage == nil)
    }

    @Test("완전히 지우는 중인 사진일 때, 이유를 알리고 다시 저장하거나 되돌릴 수 없어야 한다")
    func purgingStopsRetry() async throws {
        let form = TakenDateForm(photo: photo)
        form.day = try Date("2026-10-05T00:00:00Z", strategy: .iso8601)

        let isSaved = await form.save { _ in throw PhotoRepositoryError.photoPurging(["photo-40"]) }
        #expect(!isSaved)
        #expect(form.errorMessage == "완전히 지우는 중인 사진이라 날짜를 바꿀 수 없어요")
        #expect(!form.canSave && !form.canRevert && !form.canPickDay)
    }

    @Test("저장하는 중일 때, 다시 저장하거나 되돌릴 수 없어야 한다", .timeLimit(.minutes(1)))
    func savesOnce() async throws {
        let gate = Gate()
        let form = TakenDateForm(photo: photo)
        form.day = try Date("2026-10-05T00:00:00Z", strategy: .iso8601)
        let saving = Task { await form.save { _ in _ = await gate.enter() } }
        await gate.waitForCalls(1)

        #expect(form.isSaving)
        #expect(await form.save { _ in _ = await gate.enter() } == false)
        #expect(await form.revert { _ in _ = await gate.enter() } == false)
        await gate.open(1)
        #expect(await saving.value)
        #expect(await gate.calls == 1)
    }

    @Test("바꾼 날짜가 있을 때만, 파일 날짜로 되돌릴 수 있어야 한다")
    func revertsOnlyChangedDate() async {
        var stored: [PhotoEdits.Override<Date>] = []
        #expect(await TakenDateForm(photo: photo).revert { stored.append($0) })
        #expect(stored == [.clear])

        var unchanged = photo
        unchanged.takenAtOverride = nil
        #expect(!TakenDateForm(photo: unchanged).canRevert)
    }
}

@MainActor
struct PhotoEditorTests {
    private let base: MockPhotoRepository

    init() throws {
        base = MockPhotoRepository(library: try .load())
    }

    @Test("저장하는 동안 여러 번 눌렀을 때, 한 번에 하나씩만 보내고 마지막에 고른 값이 저장되어야 한다", .timeLimit(.minutes(1)))
    func lastFavoriteWins() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)

        editor.setFavorite(true, for: "photo-01")
        await repository.editGate.waitForCalls(1)
        editor.setFavorite(false, for: "photo-01")
        editor.setFavorite(true, for: "photo-01")
        editor.setFavorite(false, for: "photo-01")
        #expect(editor.unsavedFavorites == ["photo-01": false])
        #expect(await repository.editCalls.count == 1)

        await repository.editGate.open(1)
        await repository.editGate.waitForCalls(2)
        #expect(try await base.photo(id: "photo-01").favorite)
        #expect(editor.unsavedFavorites == ["photo-01": false])
        await repository.editGate.open(2)

        try await waitUntil { editor.unsavedFavorites.isEmpty }
        #expect(try await !base.photo(id: "photo-01").favorite)
        #expect(await repository.editCalls.count == 2)
    }

    @Test("저장에 실패했을 때, 고른 값을 들고 알리고 다시 저장하면 저장되어야 한다", .timeLimit(.minutes(1)))
    func failedFavoriteCanRetry() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 <= 1 ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)

        editor.setFavorite(true, for: "photo-01")
        try await waitUntil { !editor.failedFavoriteIds.isEmpty }
        #expect(editor.failedFavoriteIds == ["photo-01"])
        #expect(editor.unsavedFavorites == ["photo-01": true])
        #expect(editor.savedEdits.isEmpty)

        editor.retryFavorites()
        #expect(editor.failedFavoriteIds.isEmpty)
        try await waitUntil { editor.unsavedFavorites.isEmpty }
        #expect(try await base.photo(id: "photo-01").favorite)
    }

    @Test("완전히 지우는 중인 사진일 때, 고른 값을 버리고 다시 저장할 것으로 남기지 않아야 한다", .timeLimit(.minutes(1)))
    func purgingFavoriteIsDropped() async throws {
        await base.startPurging(["photo-01"])
        let editor = PhotoEditor(repository: base)

        editor.setFavorite(true, for: "photo-01")
        try await waitUntil { !editor.purgingFavoriteIds.isEmpty }
        #expect(editor.purgingFavoriteIds == ["photo-01"])
        #expect(editor.unsavedFavorites.isEmpty && editor.failedFavoriteIds.isEmpty && editor.savedEdits.isEmpty)

        editor.dismissPurgingNotice()
        #expect(editor.purgingFavoriteIds.isEmpty)
    }

    @Test("실패한 저장이 끝나기 전에 다시 눌렀을 때, 실패를 알리지 않고 새로 고른 값을 저장해야 한다", .timeLimit(.minutes(1)))
    func newChoiceReplacesFailure() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .waitThenFail : .normal })
        let editor = PhotoEditor(repository: repository)

        editor.setFavorite(false, for: "photo-40")
        await repository.editGate.waitForCalls(1)
        editor.setFavorite(true, for: "photo-40")
        editor.setFavorite(false, for: "photo-40")
        editor.setFavorite(true, for: "photo-40")
        await repository.editGate.open(1)

        try await waitUntil { editor.unsavedFavorites.isEmpty }
        #expect(editor.failedFavoriteIds.isEmpty)
        #expect(try await base.photo(id: "photo-40").favorite)
    }

    @Test("날짜와 즐겨찾기 저장이 순서를 바꿔 끝났을 때, 서로의 값을 덮지 않아야 한다", .timeLimit(.minutes(1)))
    func editsDoNotOverwriteEachOther() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .wait : .normal })
        let editor = PhotoEditor(repository: repository)
        let loader = Loader(editor: editor) { [base] in try await base.allPhotos() }
        await loader.load()
        let date = try Date("2026-12-01T03:10:00Z", strategy: .iso8601)

        editor.setFavorite(true, for: "photo-01")
        await repository.editGate.waitForCalls(1)
        try await editor.save(PhotoEdits(takenAtOverride: .set(date)), for: "photo-01")
        await repository.editGate.open(1)
        try await waitUntil { editor.unsavedFavorites.isEmpty }
        loader.applySavedEdits()

        let photo = try #require(loader.value?.first { $0.id == "photo-01" })
        #expect(photo.favorite)
        #expect(photo.takenAt == date)
    }

    @Test("저장하기 전에 시작한 읽기가 늦게 끝났을 때, 바꾼 값이 예전 값으로 돌아가지 않아야 한다", .timeLimit(.minutes(1)))
    func staleReadKeepsEdit() async throws {
        let gate = Gate()
        let editor = PhotoEditor(repository: base)
        let loader = Loader(editor: editor) { [base] in
            let photos = try await base.allPhotos()
            _ = await gate.enter()
            return photos
        }
        await gate.open(1)
        await loader.load()
        let reading = Task { await loader.load() }
        await gate.waitForCalls(2)

        try await editor.save(PhotoEdits(favorite: true), for: "photo-01")
        loader.applySavedEdits()
        #expect(loader.isFavorite("photo-01") == true)
        await gate.open(2)
        await reading.value

        #expect(loader.isFavorite("photo-01") == true)
    }

    @Test("바꾼 뒤 다시 읽기에 실패했을 때, 폴더 홈, 폴더 안, 즐겨찾기, 검색의 메모가 모두 바꾼 값으로 보여야 한다", .timeLimit(.minutes(1)))
    func everyScreenFollowsEdit() async throws {
        let repository = ScriptedRepository(base: base) { $0 <= 2 ? .normal : .fail }
        let editor = PhotoEditor(repository: repository)
        let home = FolderHomeModel(repository: repository, editor: editor)
        let day1 = FolderDetailModel(folderId: "folder-jeju-day1", repository: repository, editor: editor)
        let favorites = Loader(editor: editor) { [base] in try await FavoritePhotos(all: base.allPhotos()) }
        // 검색은 여러 목록을 한 번에 읽어 실패 순서가 섞이지 않게 목데이터에서 바로 읽는다. 바꾼 값은 같은 편집기에서 받는다.
        let search = SearchModel(repository: base, editor: editor)
        await home.loader.load()
        await day1.loader.load()
        await favorites.load()
        await search.loader.load()
        #expect(favorites.value?.photos.map(\.id).contains("photo-41") == false)

        // 1일차에서 가장 오래된 사진 쪽에 있던 필름 사진을 가장 최근 날짜로 옮긴다.
        let date = try Date("2026-12-31T06:04:00Z", strategy: .iso8601)
        try await editor.save(PhotoEdits(favorite: true, takenAtOverride: .set(date)), for: "photo-41")
        try await editor.save(PhotoEdits(takenAtOverride: .clear), for: "photo-40")
        home.loader.applySavedEdits()
        await home.loader.load()
        day1.loader.applySavedEdits()
        await day1.loader.load()
        favorites.applySavedEdits()
        search.loader.applySavedEdits()

        #expect(home.loader.value?.favoriteCount == 8)
        let travel = try #require(home.loader.value?.cards.first { $0.folder.id == "folder-travel" })
        #expect(travel.coverPhotoIds.first == "photo-41")
        let grid = try #require(day1.loader.value?.grid(filter: PhotoFilter(), expandedStackIds: []))
        // 1일차는 여행 폴더라 날짜 머리글 없이 잇고, 바뀐 날짜의 순서로 놓인다.
        #expect(day1.loader.value.map { Array(Set($0.items.map(\.day))).sorted(by: >) } == ["2026-12-31", "2026-11-20", "2026-10-02"])
        #expect(grid.photoIds.prefix(2) == ["photo-41", "photo-40"])
        #expect(favorites.value?.photos.first?.id == "photo-41")
        let memo = search.loader.value?.result(for: SearchQuery(text: "창가", offMeanings: [], scopeId: nil)).memos
            .first { $0.entry.photo?.id == "photo-40" }
        #expect(memo?.entry.caption == "2026.11.20 · 애월")
    }

    @Test("날짜를 바꿨다가 되돌렸을 때, 바꾼 값이 비고 파일의 날짜가 나와야 한다")
    func revertRestoresOriginal() async throws {
        let editor = PhotoEditor(repository: base)
        let loader = PhotoLibrary.loader(repository: base, editor: editor)
        await loader.load()
        let original = try #require(loader.value?.info(of: "photo-01")?.photo)

        try await editor.save(PhotoEdits(takenAtOverride: .set(.now)), for: "photo-01")
        loader.applySavedEdits()
        #expect(loader.value?.info(of: "photo-01")?.photo.takenAtOverride != nil)
        #expect(loader.value?.info(of: "photo-01")?.photo.takenAtOriginal == original.takenAtOriginal)

        try await editor.save(PhotoEdits(takenAtOverride: .clear), for: "photo-01")
        loader.applySavedEdits()
        #expect(loader.value?.info(of: "photo-01")?.photo == original)
        #expect(try await base.photo(id: "photo-01") == original)
    }
}

private extension Loader<[Photo]> {
    func isFavorite(_ id: Photo.ID) -> Bool? { value?.first { $0.id == id }?.favorite }
}
