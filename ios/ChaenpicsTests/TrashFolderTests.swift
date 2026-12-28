import Foundation
import Testing
@testable import Chaenpics

/// 휴지통의 폴더 칸(api/README "GET /folders/trash", "POST /folders/:id/restore", "POST /folders/:id/trash/clear").
/// 목데이터: 여행 / 2026.10 제주(바로 든 사진 4장, 1일차 12장, 2일차 11장).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TrashFolderTests {
    private static let jejuCounts = FolderCounts(photoCount: 27, folderCount: 3)
    private let defaults = UserDefaults(suiteName: "TrashFolderTests-\(UUID().uuidString)")!

    private static func trashJeju(in repository: MockPhotoRepository) async throws {
        _ = try await repository.deleteFolder("folder-jeju", mode: .trash, confirmed: jejuCounts, changeId: PhotoChange.newId())
    }

    private func load(_ repository: MockPhotoRepository, editor: PhotoEditor? = nil) async throws -> TrashContents {
        try await TrashContents.load(
            from: repository, editor: editor ?? PhotoEditor(repository: repository), emptied: EmptiedTrashFolders(defaults: defaults)
        )
    }

    // MARK: 칸과 낱장

    @Test("폴더째 버린 사진은 칸에만 있고 낱장 그리드에 겹치지 않으며, 장 수는 둘을 합쳐 한 번씩 세야 한다")
    func folderPhotosAreNotInLooseGrid() async throws {
        let repository = MockPhotoRepository(library: try .load())
        try await Self.trashJeju(in: repository)
        _ = try await repository.trashPhotos(["photo-55"], confirmedCount: 1, changeId: PhotoChange.newId())

        let trash = try await load(repository)

        let cell = try #require(trash.folders.first)
        #expect(trash.folders.count == 1)
        #expect(cell.counts == Self.jejuCounts)
        #expect(cell.subfolderCount == 2)
        #expect(trash.loosePhotos.map(\.id) == ["photo-55"])
        #expect(trash.sections.flatMap(\.cells).map(\.photo.id) == ["photo-55"])
        #expect(trash.photos.count == 28)
        #expect(Set(trash.photos.map(\.id)).count == 28)
        #expect(trash.selectableCells.count == 1)
        #expect(trash.selectableFolderIds == ["folder-jeju"])
    }

    @Test("사진이 가리키는 칸이 목록에 없으면 사진을 숨기지 않고 낱장으로 보여야 한다")
    func photosOfUnlistedCellStayLoose() async throws {
        let repository = MockPhotoRepository(library: try .load())
        try await Self.trashJeju(in: repository)

        let trash = TrashContents(photos: try await repository.trashedPhotos(), folders: [], readAt: .now)

        #expect(trash.folders.isEmpty)
        #expect(trash.loosePhotos.count == 27)
    }

    @Test("30일이 지난 빈 칸은 서버가 알리지 않아도 앱이 버린 때로 걸러야 하고, 사진이 남은 칸은 남겨야 한다")
    func expiredEmptyCellIsHidden() {
        let now = Date.now
        func cell(_ id: Folder.ID, daysAgo: Double, photoCount: Int) -> TrashedFolder {
            TrashedFolder(
                id: id, name: id, parentId: nil, deletedAt: now - daysAgo * 24 * 60 * 60, changeId: "change-\(id)", folderCount: 1,
                photoCount: photoCount
            )
        }
        let trash = TrashContents(
            photos: [],
            folders: [cell("old-empty", daysAgo: 31, photoCount: 0), cell("new-empty", daysAgo: 2, photoCount: 0),
                      cell("old-full", daysAgo: 31, photoCount: 3)],
            readAt: now
        )
        #expect(trash.folders.map(\.id).sorted() == ["new-empty", "old-full"])
        #expect(!trash.isEmpty)
    }

    @Test("칸의 남은 날은 사진과 같은 말이고, 비우기를 기다리는 사진이 있으면 그것을 먼저 보여야 한다")
    func cellStatusMatchesPhotos() async throws {
        let clock = TestClock(try Date("2027-03-01T03:00:00Z", strategy: .iso8601))
        let repository = MockPhotoRepository(library: try .load(), now: { [clock] in clock.now })
        try await Self.trashJeju(in: repository)
        clock.advance(2 * 24 * 60 * 60)

        var cell = try #require(try await load(repository).folders.first)
        #expect(cell.status(at: clock.now).title == "28일 남음")

        let one = try #require(cell.photos.first)
        _ = try await repository.purgePhotos([one.id: one.deletedAt], confirmedCount: 1)
        cell = try #require(TrashContents(
            photos: try await repository.trashedPhotos(), folders: try await repository.trashedFolders(), readAt: clock.now
        ).folders.first)
        #expect(cell.status(at: clock.now).title == "24시간 뒤 완전히 지워짐")
    }

    // MARK: 복구

    @Test("칸을 복구하면 하위 폴더까지 원래 모양으로 돌아오고 사진이 원래 폴더로 가야 한다")
    func restoreBringsBackShape() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: repository)
        try await Self.trashJeju(in: repository)
        let cell = try #require(try await load(repository, editor: editor).folders.first)

        editor.folderRestorer.restore([cell])
        await editor.folderRestorer.untilIdle()

        let done = try #require(editor.folderRestorer.restored.last)
        #expect(done.summary == "2026.10 제주 폴더를 복구했어요")
        #expect(try await repository.folders().filter { $0.parentId == "folder-jeju" }.count == 2)
        #expect(try await repository.photos(in: "folder-jeju-day1").count == 12)
        #expect(try await repository.trashedPhotos().isEmpty)
        #expect(try await repository.trashedFolders().isEmpty)
        #expect(editor.folderDeleter.changeCount > 0)
    }

    @Test("휴지통으로 보낸 알림이 떠 있는 동안 칸을 복구하면, 그 알림을 내려 되돌리기가 둘 겹치지 않아야 한다")
    func restoreRetiresDeleteNotice() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: repository)
        let folders = try await repository.folders()
        let plan = FolderDeletePlan(
            folder: try #require(folders.first { $0.id == "folder-jeju" }), folders: folders, photos: try await repository.allPhotos()
        )
        editor.folderDeleter.send(plan, mode: .trash)
        await editor.folderDeleter.untilIdle()
        #expect(editor.folderDeleter.deletions.count == 1)

        editor.folderRestorer.restore([try #require(try await load(repository, editor: editor).folders.first)])
        await editor.folderRestorer.untilIdle()

        #expect(editor.folderDeleter.deletions.isEmpty)
        #expect(editor.folderRestorer.restored.count == 1)
    }

    @Test("같은 이름이 생겼으면 묻지 않고 번호를 붙이고, 알림에 새 이름을 적어야 한다")
    func restoreRenamesOnClash() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: repository)
        try await Self.trashJeju(in: repository)
        _ = try await repository.createFolder(name: "2026.10 제주", parentId: "folder-travel")
        let cell = try #require(try await load(repository, editor: editor).folders.first)

        editor.folderRestorer.restore([cell])
        await editor.folderRestorer.untilIdle()

        let done = try #require(editor.folderRestorer.restored.last)
        #expect(done.restore.name == "2026.10 제주 (2)")
        #expect(done.summary == "같은 이름이 있어 2026.10 제주 폴더를 2026.10 제주 (2) 이름으로 복구했어요")
    }

    @Test("원래 위 폴더가 없으면 맨 위로 복구하고 알림이 그 까닭과 자리를 말해야 한다")
    func restoreToTopWhenParentGone() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: repository)
        try await Self.trashJeju(in: repository)
        let folders = try await repository.folders()
        let travel = FolderDeletePlan(
            folder: try #require(folders.first { $0.id == "folder-travel" }), folders: folders, photos: try await repository.allPhotos()
        )
        _ = try await repository.deleteFolder("folder-travel", mode: .remove, confirmed: travel.removing, changeId: PhotoChange.newId())
        let cell = try #require(try await load(repository, editor: editor).folders.first)

        editor.folderRestorer.restore([cell])
        await editor.folderRestorer.untilIdle()

        let done = try #require(editor.folderRestorer.restored.last)
        #expect(done.restore.parentId == nil)
        #expect(done.summary == "원래 위 폴더가 없어 2026.10 제주 폴더를 맨 위에 복구했어요")
        #expect(try await repository.photos(in: "folder-jeju-day2").count == 11)
    }

    @Test("칸에서 한 장만 복구하면 버린 폴더가 아니라 살아 있는 가장 가까운 위 폴더로 가고, 칸의 수가 줄어야 한다")
    func loosePhotoFromCellGoesToLiveAncestor() async throws {
        let repository = MockPhotoRepository(library: try .load())
        try await Self.trashJeju(in: repository)
        let photo = try #require(try await load(repository).folders.first?.photos.first { $0.photo.folderId == "folder-jeju-day1" })

        _ = try await repository.restorePhotos([photo.id], confirmedCount: 1, changeId: PhotoChange.newId())

        #expect(try await repository.photos(in: "folder-travel").contains { $0.id == photo.id })
        #expect(try await repository.trashedFolders().first?.photoCount == 26)
    }

    @Test("지우는 중인 사진이 든 칸은 복구가 거절되어 알림이 그 이유를 말해야 한다")
    func purgingCellIsRefused() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: repository)
        try await Self.trashJeju(in: repository)
        let photo = try #require(try await repository.trashedPhotos().first)
        await repository.startPurging([photo.id])
        let trash = try await load(repository, editor: editor)
        let cell = try #require(trash.folders.first)
        #expect(!cell.isRestorable)
        #expect(trash.selectableFolderIds.isEmpty)

        editor.folderRestorer.restore([cell])
        await editor.folderRestorer.untilIdle()

        let failure = try #require(editor.folderRestorer.failures.first)
        #expect(failure.reason == .purging)
        #expect(failure.message == "완전히 지우는 중인 사진이 있어 2026.10 제주 폴더를 복구하지 않았어요")
    }

    @Test("복구를 되돌리면 같은 칸으로 휴지통에 돌아가고, 그 뒤 안에 폴더를 넣었으면 폴더가 바뀌었다고 알려야 한다")
    func undoRestore() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: repository)
        try await Self.trashJeju(in: repository)
        editor.folderRestorer.restore([try #require(try await load(repository, editor: editor).folders.first)])
        await editor.folderRestorer.untilIdle()
        let done = try #require(editor.folderRestorer.restored.last)
        let added = try await repository.createFolder(name: "3일차", parentId: "folder-jeju")

        #expect(!(await editor.runUndo(done.id, prompt: done.undoPrompt(in: editor.folderRestorer))))
        #expect(editor.undoFailures.first?.message
            == "그 뒤에 복구한 폴더의 이름이나 자리를 바꿨거나 그 안에 폴더나 사진을 넣어서 하나도 되돌리지 않았어요")

        _ = try await repository.deleteFolder(
            added.id, mode: .remove, confirmed: FolderCounts(photoCount: 0, folderCount: 0), changeId: PhotoChange.newId()
        )
        #expect(await editor.runUndo(done.id, prompt: done.undoPrompt(in: editor.folderRestorer)))
        let cell = try #require(try await load(repository, editor: editor).folders.first)
        #expect(cell.counts == Self.jejuCounts)
        #expect(cell.status(at: .now).title == "30일 남음")
    }

    // MARK: 비우기와 빼기

    @Test("사진이 다 지워진 칸은 비우기를 누른 칸만 휴지통에서 빼고, 하나씩 꺼내 빈 칸은 남겨야 한다")
    func clearsOnlyEmptiedCells() async throws {
        // 잠금(올린 뒤 30일)이 풀린 때다.
        let clock = TestClock(try Date("2027-03-01T03:00:00Z", strategy: .iso8601))
        let repository = MockPhotoRepository(library: try .load(), purgeWait: 0, now: { [clock] in clock.now })
        try await Self.trashJeju(in: repository)
        let cell = try #require(try await load(repository).folders.first)
        for batch in stride(from: 0, to: cell.photos.count, by: 25).map({ Array(cell.photos[$0..<min($0 + 25, cell.photos.count)]) }) {
            _ = try await repository.purgePhotos(PurgeTarget(photos: batch).deletedAtById, confirmedCount: batch.count)
        }

        // 비우기를 누르지 않았으면 빈 폴더 모양을 복구할 수 있게 남긴다.
        let kept = try #require(try await load(repository).folders.first)
        #expect(kept.photos.isEmpty)
        #expect(kept.folder.photoCount == 0)

        EmptiedTrashFolders(defaults: defaults).add([kept.folder])
        let trash = try await load(repository)
        #expect(trash.folders.isEmpty)
        #expect(trash.unclearedCount == 0)
        #expect(try await repository.trashedFolders().isEmpty)
        #expect(EmptiedTrashFolders(defaults: defaults).changeIds.isEmpty)
    }

    @Test("사진이 남은 칸은 빼지 않아야 한다(서버의 trash_folder_not_empty)")
    func clearRefusedWhilePhotosRemain() async throws {
        let repository = MockPhotoRepository(library: try .load())
        try await Self.trashJeju(in: repository)
        await #expect(throws: PhotoRepositoryError.trashFolderNotEmpty(photoCount: 27)) {
            try await repository.clearTrashedFolder("folder-jeju")
        }
    }

    @Test("빈 하위 폴더만 든 칸도 복구할 수 있어야 한다")
    func emptyShellCanBeRestored() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: repository)
        let shell = try await repository.createFolder(name: "빈 여행", parentId: nil)
        _ = try await repository.createFolder(name: "첫날", parentId: shell.id)
        _ = try await repository.deleteFolder(
            shell.id, mode: .trash, confirmed: FolderCounts(photoCount: 0, folderCount: 2), changeId: PhotoChange.newId()
        )
        let cell = try #require(try await load(repository, editor: editor).folders.first)
        #expect(cell.counts == FolderCounts(photoCount: 0, folderCount: 2))

        editor.folderRestorer.restore([cell])
        await editor.folderRestorer.untilIdle()

        #expect(try await repository.folders().contains { $0.parentId == shell.id && $0.name == "첫날" })
    }

    // MARK: 글

    @Test("복구 확인 창은 한 칸이면 이름과 안에 든 수를, 여럿이면 폴더와 사진 수를 말해야 한다")
    func restoreQuestionWording() async throws {
        let repository = MockPhotoRepository(library: try .load())
        try await Self.trashJeju(in: repository)
        let cell = try #require(try await load(repository).folders.first)
        let one = TrashRestoreQuestion(cells: [cell], loosePhotos: [])
        #expect(one.title == "2026.10 제주 폴더를 복구할까요?")
        #expect(one.message == "하위 폴더 2개와 사진 27장도 함께 복구해요")

        let photo = try #require(try await repository.allPhotos().first)
        let mixed = TrashRestoreQuestion(cells: [cell], loosePhotos: [photo])
        #expect(mixed.title == "폴더 1개와 사진 28장을 복구할까요?")
        #expect(mixed.message == nil)

        #expect(TrashScreen.summary(folders: [cell], photos: [photo]).hasPrefix("폴더 1개, 28장 선택 · "))
        #expect(TrashScreen.summary(folders: [], photos: []) == "0장 선택")
        #expect(EmptyTrashFolderPurge(folders: [cell.folder]).title == "2026.10 제주 폴더를 완전히 지울까요?")
    }
}
