import Foundation
import SwiftUI
import Testing
@testable import Chaenpics

/// 인물, 반려동물, 태그 하나의 연결 보기와 즐겨찾기에서 사진을 고르는 것. 어느 탭에서 열었든 고를 수 있다(소유자 결정, 2026-12-31).
@MainActor
struct SelectEverywhereTests {
    private let base: MockPhotoRepository

    init() throws { base = MockPhotoRepository(library: try .load()) }

    /// 그리드의 칸. 같은 날 같은 곳에서 찍은 칸은 이름이 같아서 이름이 아니라 차례로 누른다.
    private func cells(_ screen: HostedScreen) -> [NSObject] {
        screen.elements.filter { $0.accessibilityLabel?.contains(", 2026.") == true && $0.accessibilityTraits.contains(.button) }
    }

    private func photoCount(_ screen: HostedScreen) -> Int { cells(screen).count }

    private func pickedCells(_ screen: HostedScreen) -> Int { cells(screen).count(where: \.isSelected) }

    /// "선택"을 누르고 `from`칸부터 `count`칸을 고른다. 막대가 바뀐 뒤에 눌러야 칸이 사진을 열지 않고 골라진다.
    private func pick(_ count: Int, from start: Int = 0, on screen: HostedScreen) async throws {
        try await screen.tap("선택")
        try await screen.find("선택 취소")
        for index in 0..<count {
            #expect(cells(screen)[start + index].accessibilityActivate())
            try await waitUntil { pickedCount(screen) == index + 1 }
        }
    }

    /// 선택 막대의 "3장 선택 · 18.4MB"에서 장 수. 고르는 중이 아니면 nil이다.
    private func pickedCount(_ screen: HostedScreen) -> Int? {
        let label = screen.elements.compactMap(\.accessibilityLabel).first { $0.contains("장 선택") }
        return label.flatMap { Int($0.prefix { $0.isNumber }) }
    }

    private func favoriteIds(_ repository: any PhotoRepository) async throws -> Set<Photo.ID> {
        Set(try await repository.allPhotos().filter(\.favorite).map(\.id))
    }

    /// 인물 탭 밖에서 연 연결 보기. 탭들은 합친 뒤 다시 열 수 없어 `didMerge`를 넘기지 않는다.
    private func connections(_ tagId: Chaenpics.Tag.ID, repository: any PhotoRepository, editor: PhotoEditor) throws -> HostedScreen {
        try HostedScreen(ConnectionsScreen(
            tagId: tagId, model: PeopleModel(repository: repository, editor: editor), repository: repository, open: { _, _, _ in }
        ), pushed: true)
    }

    private func pickAll(_ screen: HostedScreen, count: Int) async throws {
        #expect(photoCount(screen) == count)
        try await pick(count, on: screen)
    }

    @Test("다른 탭에서 연 태그 하나를 고를 때, 고른 사진에만 즐겨찾기가 바뀌고 이름 바꾸기와 \"이 사람이 아니에요\"는 없어야 한다", .timeLimit(.minutes(1)))
    func tagSelectsOnlyPicked() async throws {
        let editor = PhotoEditor(repository: base)
        let screen = try connections("tag-cafe", repository: base, editor: editor)
        try await waitUntil { photoCount(screen) == 5 }
        let before = try await favoriteIds(base)
        try await pick(1, on: screen)
        #expect(!screen.exists("고른 사진은 카페 아니에요") && !screen.exists("이름 · 숨기기"))
        try await screen.tap("고른 사진 즐겨찾기")
        try await screen.find("선택")
        let changed = try await favoriteIds(base).symmetricDifference(before)
        let cafe = Set(try await base.photoTags().filter { $0.tagId == "tag-cafe" }.map(\.photoId))
        #expect(changed.count == 1 && changed.isSubset(of: cafe), "고른 한 장만 바뀐다: \(changed)")
        #expect(editor.batchChanges.map(\.count) == [1])
    }

    @Test("고른 사진에서 태그를 떼 그 태그 화면에서 빠지면, 고른 것에서도 빠지고 다시 붙여도 저절로 골라지지 않아야 한다", .timeLimit(.minutes(1)))
    func droppedTagUnpicks() async throws {
        let editor = PhotoEditor(repository: base)
        let screen = try connections("tag-cafe", repository: base, editor: editor)
        try await waitUntil { photoCount(screen) == 5 }
        try await pickAll(screen, count: 5)

        editor.setTag("tag-cafe", isOn: false, for: "photo-21")
        try await waitUntil { editor.unsavedTags.isEmpty && photoCount(screen) == 4 }
        try await waitUntil { pickedCount(screen) == 4 && pickedCells(screen) == 4 }

        editor.setTag("tag-cafe", isOn: true, for: "photo-21")
        try await waitUntil { editor.unsavedTags.isEmpty && photoCount(screen) == 5 }
        #expect(pickedCount(screen) == 4 && pickedCells(screen) == 4)
    }

    @Test("이웃으로 좁히고 가운데를 옮긴 뒤, 보이지 않게 된 사진은 고른 것에서 빠져 다음 일괄 작업에 들지 않아야 한다", .timeLimit(.minutes(1)))
    func narrowingAndCenterLimitPicks() async throws {
        let editor = PhotoEditor(repository: base)
        let screen = try connections("tag-mom", repository: base, editor: editor)
        try await waitUntil { photoCount(screen) == 7 }
        try await pickAll(screen, count: 7)
        // 엄마와 카페가 함께 나온 사진은 photo-40 한 장이다.
        try await screen.tap("카페, 함께 1장")
        try await waitUntil { photoCount(screen) == 1 }
        try await waitUntil { pickedCount(screen) == 1 }
        // 풀어도 빠진 여섯 장은 다시 골라지지 않는다.
        try await screen.tap("카페, 함께 1장")
        try await waitUntil { photoCount(screen) == 7 }
        #expect(pickedCount(screen) == 1)

        try await screen.tap("카페, 함께 1장")
        try await screen.tap("카페 가운데로 옮기기")
        try await screen.find("가운데 카페, 5장")
        try await waitUntil { photoCount(screen) == 5 }
        #expect(pickedCount(screen) == 1 && pickedCells(screen) == 1)

        let before = try await favoriteIds(base)
        try await screen.tap("고른 사진 즐겨찾기")
        try await screen.find("선택")
        #expect(try await favoriteIds(base) == before.subtracting(["photo-40"]), "남은 한 장만 바뀐다")
    }

    @Test("즐겨찾기에서 고른 사진의 즐겨찾기가 꺼지면, 화면과 고른 것에서 빠지고 다시 켜면 보이되 골라지지 않아야 한다", .timeLimit(.minutes(1)))
    func favoritesUnpickWhenTurnedOff() async throws {
        let editor = PhotoEditor(repository: base)
        let screen = try HostedScreen(FavoritesScreen(repository: base, editor: editor) { _ in }, pushed: true)
        try await screen.find("7장")
        try await waitUntil { photoCount(screen) == 7 }
        try await pickAll(screen, count: 7)

        try await editor.save(PhotoEdits(favorite: false), for: "photo-30")
        try await screen.find("6장")
        try await waitUntil { pickedCount(screen) == 6 }

        try await editor.save(PhotoEdits(favorite: true), for: "photo-30")
        try await screen.find("7장")
        #expect(pickedCount(screen) == 6 && pickedCells(screen) == 6)
    }

    @Test("고른 이웃의 사진을 모두 지우는 동안, 그래프에 0장으로 남아 눌러 풀 수 있어야 한다", .timeLimit(.minutes(1)))
    func neighborStaysWhileTrashing() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let screen = try connections("tag-mom", repository: repository, editor: editor)
        try await waitUntil { photoCount(screen) == 7 }
        try await screen.tap("카페, 함께 1장")
        try await screen.find("엄마 + 카페")
        let photos = try await base.allPhotos().filter { $0.id == "photo-40" }
        editor.batchSender.send(BatchForm(target: BatchTarget(action: .trash, photos: photos), editor: editor))
        try await screen.find("조건에 모두 맞는 사진이 없어요")
        try await screen.tap("카페, 함께 0장")
        try await waitUntil { !screen.exists("엄마 + 카페") && photoCount(screen) == 6 }
        #expect(!screen.exists("카페, 함께 0장"), "풀면 0장인 이웃은 그래프에서 빠진다")
        await repository.editGate.open(1)
        await editor.batchSender.untilIdle()
    }

    @Test("고른 여행의 사진을 모두 지우는 동안, 여행 칸이 남아 풀 수 있어야 한다", .timeLimit(.minutes(1)))
    func tripStaysWhileTrashing() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let screen = try connections("tag-cafe", repository: repository, editor: editor)
        try await waitUntil { photoCount(screen) == 5 }
        try await screen.tap("2026.10 제주, 2장")
        try await screen.find("카페 + 2026.10 제주")
        let trip = try await base.allPhotos().filter { ["photo-40", "photo-41"].contains($0.id) }
        editor.batchSender.send(BatchForm(target: BatchTarget(action: .trash, photos: trip), editor: editor))
        try await screen.find("조건에 모두 맞는 사진이 없어요")
        #expect(screen.exists("여행") && screen.exists("2026.10 제주, 0장"))

        try await screen.tap("2026.10 제주, 0장")
        try await waitUntil { !screen.exists("카페 + 2026.10 제주") && photoCount(screen) == 3 }
        await repository.editGate.open(1)
        await editor.batchSender.untilIdle()
    }

    @Test("가운데의 사진을 모두 지우는 동안, 태그에서 붙이라는 안내가 나오지 않아야 한다", .timeLimit(.minutes(1)))
    func noEmptyHintWhileTrashing() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let screen = try connections("tag-calm", repository: repository, editor: editor)
        try await waitUntil { photoCount(screen) == 1 }
        let ids = Set(try await base.photoTags().filter { $0.tagId == "tag-calm" }.map(\.photoId))
        let photos = try await base.allPhotos().filter { ids.contains($0.id) }
        editor.batchSender.send(BatchForm(target: BatchTarget(action: .trash, photos: photos), editor: editor))
        try await waitUntil { photoCount(screen) == 0 }
        try await screen.find("가운데 차분함, 0장")
        #expect(!screen.exists("아직 사진이 없어요. 사진 정보의 태그에서 붙일 수 있어요"))
        await repository.editGate.open(1)
        await editor.batchSender.untilIdle()
    }

    @Test("폴더 탭에서 사진 정보의 반려동물을 열어 고른 사진을 바꿨을 때, 탭 아래 되돌리기로 돌아와야 한다", .timeLimit(.minutes(1)))
    func undoFromFolderTab() async throws {
        let editor = PhotoEditor(repository: base)
        let screen = try HostedScreen(FolderHomeScreen(repository: base, editor: editor))
        try await screen.tap("받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요")
        try await waitUntil { photoCount(screen) > 0 }
        try await screen.tap(try await base.photo(id: "photo-03").spokenSummary)
        try await screen.tap("정보 보기")
        try await waitUntil { !screen.exists("받은 편지함, 10장") }
        try await screen.tap("콩이")
        try await screen.find("가운데 콩이, 14장")
        try await waitUntil { photoCount(screen) == 14 }
        // 맨 앞 칸(아래에 열어 둔 사진 화면과 같은 사진)은 이 시험 틀에서 눌러도 골라지지 않았다.
        // 손가락으로는 골라진다(`SelectEverywhereUITests.testTagFromFolderTab`).
        try await pickAndUndo(from: 1, on: screen)
    }

    @Test("인물 탭에서 반려동물을 열었을 때, 고를 수 있고 \"이 사람이 아니에요\"는 없으며 되돌리기로 돌아와야 한다", .timeLimit(.minutes(1)))
    func undoFromPeopleTab() async throws {
        let editor = PhotoEditor(repository: base)
        let screen = try HostedScreen(PeopleScreen(repository: base, editor: editor))
        try await screen.tap("콩이, 14장")
        try await screen.find("가운데 콩이, 14장")
        try await waitUntil { photoCount(screen) == 14 }
        try await pickAndUndo(on: screen) {
            #expect(!screen.exists("고른 사진은 콩이 아니에요"))
        }
    }

    @Test("인물 탭에서 연 사람은 고른 사진에 \"이 사람이 아니에요\"가 그대로 있어야 한다", .timeLimit(.minutes(1)))
    func personInPeopleTabKeepsUnname() async throws {
        let screen = try HostedScreen(PeopleScreen(repository: base, editor: PhotoEditor(repository: base)))
        try await screen.tap("엄마, 7장")
        try await waitUntil { photoCount(screen) == 7 }
        try await pick(1, on: screen)
        try await screen.find("고른 사진은 엄마 아니에요")
    }

    /// 한 장을 골라 즐겨찾기를 바꾸고, 탭 아래 알림의 되돌리기로 돌린다.
    private func pickAndUndo(from start: Int = 0, on screen: HostedScreen, whilePicked: () -> Void = {}) async throws {
        let before = try await favoriteIds(base)
        try await pick(1, from: start, on: screen)
        whilePicked()
        try await screen.tap("고른 사진 즐겨찾기")
        try await waitUntil { (try? await favoriteIds(base)) != before }
        try await screen.tap("되돌리기")
        try await screen.tap("즐겨찾기 되돌리기")
        try await waitUntil { (try? await favoriteIds(base)) == before }
    }
}

/// 즐겨찾기 1만 장을 고르는 동안 화면을 다시 그릴 때마다 사진을 다시 묶지 않는지. 시간은 바쁜 맥에서 흔들려서,
/// 들고 있는 칸을 그대로(같은 저장 공간으로) 주는지로 본다.
@MainActor
struct FavoritesRedrawTests {
    @Test("즐겨찾기가 1만 장일 때, 보내는 사진이 없으면 다시 그릴 때마다 묶어 둔 칸을 다시 만들지 않고 그대로 줘야 한다")
    func redrawDoesNotRegroup() throws {
        var library = try MockLibrary.load()
        try library.addCopies(10_000)
        let photos = library.photos.map { photo in
            var photo = photo
            photo.favorite = photo.deletedAt == nil
            return photo
        }
        let value = FavoritePhotos(all: photos, folders: library.folders, tags: library.tags, photoTags: library.photoTags, inboxId: "folder-inbox")
        let storage = { (cells: [PhotoGridCell]) in cells.withUnsafeBufferPointer { $0.baseAddress } }
        let first = value.shown(hiding: [])
        #expect(first.photoCount == value.photos.count && value.photos.count > 10_000)
        for _ in 0..<10 {
            #expect(storage(value.shown(hiding: []).cells) == storage(first.cells), "다시 그릴 때 칸을 새로 만들었다")
        }
    }
}
