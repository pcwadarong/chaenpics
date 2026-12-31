import Foundation
import Testing
@testable import Chaenpics

/// 뒤에서 휴지통으로 보내는 동안(`BatchSender`) 인물 한 명 화면과 즐겨찾기에서 그 사진이 빠지는지.
@MainActor
struct PendingTrashScreenTests {
    private let base: MockPhotoRepository

    init() throws { base = MockPhotoRepository(library: try .load()) }

    private func photoCount(_ screen: HostedScreen) -> Int {
        screen.elements.count { $0.accessibilityLabel?.contains(", 2026.") == true && $0.accessibilityTraits.contains(.button) }
    }

    private func trash(_ id: Photo.ID, _ editor: PhotoEditor) async throws {
        let photo = try #require(try await base.allPhotos().first { $0.id == id })
        editor.batchSender.send(BatchForm(target: BatchTarget(action: .trash, photos: [photo]), editor: editor))
    }

    @Test("이웃으로 좁힌 사진을 지우는 동안, 사진과 장 수가 바로 빠지고 0장이면 빈 문구를 보이며, 실패하면 고른 이웃 그대로 돌아와야 한다", .timeLimit(.minutes(1)))
    func connectionsHideTrashing() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .waitThenFail })
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(PeopleScreen(repository: repository, editor: editor))
        try await screen.tap("엄마, 7장")
        try await waitUntil { photoCount(screen) == 7 }
        try await screen.tap("카페, 함께 1장")
        try await waitUntil { photoCount(screen) == 1 }

        try await trash("photo-40", editor)
        try await screen.find("조건에 모두 맞는 사진이 없어요")
        #expect(photoCount(screen) == 0)
        #expect(screen.exists("가운데 엄마, 6장") && screen.exists("엄마 + 카페") && screen.exists("0장"))

        await repository.editGate.open(1)
        await editor.batchSender.untilIdle()
        try await waitUntil { photoCount(screen) == 1 }
        #expect(screen.exists("가운데 엄마, 7장") && screen.element("카페, 함께 1장")?.isSelected == true)
        #expect(!screen.exists("조건에 모두 맞는 사진이 없어요"))
    }

    @Test("좁히지 않고 지운 사진이 들어가면, 기다리는 동안 빠진 채로 있다가 이웃과 여행의 장 수까지 줄어야 한다", .timeLimit(.minutes(1)))
    func connectionsKeepHiddenAfterSave() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(PeopleScreen(repository: repository, editor: editor))
        try await screen.tap("엄마, 7장")
        try await waitUntil { photoCount(screen) == 7 }

        try await trash("photo-40", editor)
        try await waitUntil { photoCount(screen) == 6 }
        #expect(screen.exists("가운데 엄마, 6장") && screen.exists("콩이, 함께 2장") && !screen.exists("카페, 함께 1장"))

        await repository.editGate.open(1)
        await editor.batchSender.untilIdle()
        try await screen.find("가운데 엄마, 6장")
        #expect(photoCount(screen) == 6 && !screen.exists("카페, 함께 1장"))
    }

    @Test("즐겨찾기한 사진을 지우는 동안, 그 칸과 장 수가 바로 빠지고 실패하면 다시 보여야 한다", .timeLimit(.minutes(1)))
    func favoritesHideTrashing() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .waitThenFail })
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(FavoritesScreen(repository: repository, editor: editor) { _ in })
        try await screen.find("7장")
        try await waitUntil { photoCount(screen) == 7 }

        try await trash("photo-30", editor)
        try await screen.find("6장")
        #expect(photoCount(screen) == 6)

        await repository.editGate.open(1)
        await editor.batchSender.untilIdle()
        try await screen.find("7장")
        try await waitUntil { photoCount(screen) == 7 }
    }

    @Test("즐겨찾기한 사진을 모두 지우는 동안, 빈 문구를 보여야 한다", .timeLimit(.minutes(1)))
    func favoritesShowEmpty() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(FavoritesScreen(repository: repository, editor: editor) { _ in })
        try await waitUntil { photoCount(screen) == 7 }
        let favorites = try await base.allPhotos().filter(\.favorite)
        editor.batchSender.send(BatchForm(target: BatchTarget(action: .trash, photos: favorites), editor: editor))
        try await screen.find("즐겨찾기한 사진이 없어요")
        #expect(photoCount(screen) == 0)
        await repository.editGate.open(1)
        await editor.batchSender.untilIdle()
    }

    @Test("둘 다 즐겨찾기인 RAW와 JPEG 묶음에서 한 장만 지우는 동안, 남은 한 장만 칸과 장 수, 고른 대상에 있어야 한다")
    func favoritesHideOneOfPair() async throws {
        var library = try MockLibrary.load()
        let index = try #require(library.photos.firstIndex { $0.id == "photo-30" })
        let jpeg = try library.photos[index].changing(id: "photo-30", ["bundleId": "bundle-30"])
        let raw = try jpeg.changing(id: "photo-30-raw", ["mime": "image/x-adobe-dng", "fileName": "photo-30-raw.DNG"])
        library.photos[index] = jpeg
        library.photos.insert(raw, at: index)
        let favorites = FavoritePhotos(
            all: library.photos, folders: library.folders, tags: library.tags, photoTags: library.photoTags, inboxId: "folder-inbox"
        )
        let pair = { (cells: [PhotoGridCell]) in cells.filter { $0.photo.bundleId == "bundle-30" } }
        let all = favorites.shown(hiding: [])
        #expect(pair(all.cells).map { $0.photos.map(\.id) } == [["photo-30", "photo-30-raw"]])

        let withoutRaw = favorites.shown(hiding: ["photo-30-raw"])
        #expect(pair(withoutRaw.cells).map { $0.photos.map(\.id) } == [["photo-30"]])
        #expect(withoutRaw.photoCount == all.photoCount - 1 && withoutRaw.cells.count == all.cells.count)
        var selection = PhotoSelection()
        selection.selectAll(withoutRaw.cells)
        let picked = selection.selected(in: withoutRaw.cells).photos.map(\.id)
        #expect(picked.count == withoutRaw.photoCount && picked.contains("photo-30") && !picked.contains("photo-30-raw"))

        let withoutJpeg = favorites.shown(hiding: ["photo-30"])
        #expect(pair(withoutJpeg.cells).map { $0.photos.map(\.id) } == [["photo-30-raw"]])
        #expect(withoutJpeg.photoCount == all.photoCount - 1 && withoutJpeg.cells.count == all.cells.count)
    }
}
