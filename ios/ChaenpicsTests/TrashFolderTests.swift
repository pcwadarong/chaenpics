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

    private func load(_ repository: any PhotoRepository, editor: PhotoEditor? = nil) async throws -> TrashContents {
        try await TrashContents.load(from: repository, editor: editor ?? PhotoEditor(repository: repository))
    }

    private var emptied: EmptiedTrashFolders { EmptiedTrashFolders(defaults: defaults) }

    private func clearer(_ repository: any PhotoRepository, deleter: FolderDeleter? = nil) -> TrashFolderClearer {
        TrashFolderClearer(repository: repository, deleter: deleter ?? FolderDeleter(repository: repository), emptied: emptied)
    }

    /// 읽은 뒤 빼기까지 마친 휴지통.
    private func loadAndClear(_ repository: any PhotoRepository, with clearer: TrashFolderClearer) async throws -> TrashContents {
        clearer.clear(in: try await load(repository))
        await clearer.untilIdle()
        return try await load(repository)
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
        let batch = editor.folderRestorer.latestBatch
        let batchId = try #require(batch.first?.batchId)
        let added = try await repository.createFolder(name: "3일차", parentId: "folder-jeju")

        #expect(!(await editor.runUndo(batchId, prompt: batch.undoPrompt(in: editor.folderRestorer))))
        #expect(editor.undoFailures.first?.message
            == "그 뒤에 복구한 폴더의 이름이나 자리를 바꿨거나 그 안에 폴더나 사진을 넣어서 하나도 되돌리지 않았어요")

        _ = try await repository.deleteFolder(
            added.id, mode: .remove, confirmed: FolderCounts(photoCount: 0, folderCount: 0), changeId: PhotoChange.newId()
        )
        #expect(await editor.runUndo(batchId, prompt: batch.undoPrompt(in: editor.folderRestorer)))
        let cell = try #require(try await load(repository, editor: editor).folders.first)
        #expect(cell.counts == Self.jejuCounts)
        #expect(cell.status(at: .now).title == "30일 남음")
    }

    @Test("여러 칸을 한 번에 복구하면 알림 하나가 모든 칸과 앞 칸의 바뀐 자리를 말하고, 되돌리기는 모든 칸을 휴지통에 돌려야 한다")
    func multiCellRestoreNotice() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: repository)
        let restorer = editor.folderRestorer
        try await Self.trashJeju(in: repository)
        let folders = try await repository.folders()
        let travel = FolderDeletePlan(
            folder: try #require(folders.first { $0.id == "folder-travel" }), folders: folders, photos: try await repository.allPhotos()
        )
        _ = try await repository.deleteFolder("folder-travel", mode: .remove, confirmed: travel.removing, changeId: PhotoChange.newId())
        let shell = try await repository.createFolder(name: "빈 여행", parentId: nil)
        _ = try await repository.deleteFolder(shell.id, mode: .trash, confirmed: FolderCounts(photoCount: 0, folderCount: 1), changeId: PhotoChange.newId())
        let trash = try await load(repository, editor: editor)
        // 제주가 먼저 끝나도 뒤의 칸 알림이 앞의 것을 가리지 않는다.
        let cells = [try #require(trash.folder("folder-jeju")), try #require(trash.folder(shell.id))]

        restorer.restore(cells)
        await restorer.untilIdle()

        let batch = restorer.latestBatch
        #expect(batch.count == 2)
        #expect(batch.summary == "폴더 2개를 복구했어요\n원래 위 폴더가 없어 2026.10 제주 폴더를 맨 위에 복구했어요")
        let prompt = batch.undoPrompt(in: restorer)
        #expect(prompt.detail == "폴더 2개와 사진 27장을 다시 휴지통으로 보내요. 남은 날은 30일부터 다시 세요")
        #expect(prompt.count == 27)

        #expect(await editor.runUndo(try #require(batch.first?.batchId), prompt: prompt))
        #expect(restorer.restored.isEmpty)
        #expect(Set(try await repository.trashedFolders().map(\.id)) == ["folder-jeju", shell.id])

        // 한 칸만 복구한 알림은 그 칸의 글 그대로다.
        restorer.restore([try #require(try await load(repository, editor: editor).folder(shell.id))])
        await restorer.untilIdle()
        #expect(restorer.latestBatch.summary == "빈 여행 폴더를 복구했어요")
        #expect(restorer.latestBatch.undoPrompt(in: restorer).detail == "빈 여행 폴더를 다시 휴지통으로 보내요. 남은 날은 30일부터 다시 세요")
    }

    @Test("여러 칸을 되돌리다 뒤 칸에서 막히면, 앞 칸은 되돌렸다고 사실대로 알리고 다시 시도할 칸만 남겨야 한다")
    func partlyUndoneBatchSaysWhatWasUndone() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: repository)
        let restorer = editor.folderRestorer
        try await Self.trashJeju(in: repository)
        let shell = try await repository.createFolder(name: "빈 여행", parentId: nil)
        _ = try await repository.deleteFolder(shell.id, mode: .trash, confirmed: FolderCounts(photoCount: 0, folderCount: 1), changeId: PhotoChange.newId())
        let trash = try await load(repository, editor: editor)
        restorer.restore([try #require(trash.folder("folder-jeju")), try #require(trash.folder(shell.id))])
        await restorer.untilIdle()
        let batch = restorer.latestBatch
        // 뒤 칸만 그 뒤에 바뀌었다. 앞 칸(제주)은 되돌릴 수 있다.
        _ = try await repository.createFolder(name: "안", parentId: shell.id)

        #expect(!(await editor.runUndo(try #require(batch.first?.batchId), prompt: batch.undoPrompt(in: restorer))))

        #expect(editor.undoFailures.first?.message == "2026.10 제주 폴더는 되돌렸어요. "
            + "그 뒤에 복구한 폴더의 이름이나 자리를 바꿨거나 그 안에 폴더나 사진을 넣어서 빈 여행 폴더는 되돌리지 않았어요")
        #expect(try await repository.trashedFolders().map(\.id) == ["folder-jeju"])
        #expect(restorer.restored.map(\.cell.id) == [shell.id])
    }

    @Test("휴지통으로 보낸 폴더를 지우기 줄이 끝나기 전에 칸에서 복구하면, 뒤 폴더가 지워져도 복구한 폴더의 화면은 닫지 않아야 한다")
    func restoredBeforeLineEndsStaysOpen() async throws {
        let base = MockPhotoRepository(library: try .load())
        // 두 번째 지우기(간직)는 문이 열릴 때까지 기다린다. 칸 복구는 세 번째 바꾸기라 바로 된다.
        let repository = ScriptedRepository(base: base, editStep: { $0 == 2 ? .wait : .normal })
        let editor = PhotoEditor(repository: repository)
        let deleter = editor.folderDeleter
        let folders = try await base.folders()
        let photos = try await base.allPhotos()
        func plan(_ id: Folder.ID) throws -> FolderDeletePlan {
            FolderDeletePlan(folder: try #require(folders.first { $0.id == id }), folders: folders, photos: photos)
        }
        deleter.send(try plan("folder-jeju"), mode: .trash)
        deleter.send(try plan("folder-keep"), mode: .remove)
        await repository.editGate.waitForCalls(1)
        #expect(deleter.justGone.folderIds == ["folder-jeju", "folder-jeju-day1", "folder-jeju-day2"])

        editor.folderRestorer.restore([try #require(try await load(repository, editor: editor).folder("folder-jeju"))])
        await editor.folderRestorer.untilIdle()
        #expect(editor.folderRestorer.restored.count == 1)
        await repository.editGate.open(1)
        await deleter.untilIdle()

        #expect(deleter.justGone.folderIds == ["folder-keep"])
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
        let clearer = clearer(repository)
        let kept = try #require(try await loadAndClear(repository, with: clearer).folders.first)
        #expect(kept.photos.isEmpty)
        #expect(kept.folder.photoCount == 0)

        emptied.add([cell])
        let trash = try await loadAndClear(repository, with: clearer)
        #expect(trash.folders.isEmpty)
        #expect(clearer.unclearedIds.isEmpty)
        #expect(try await repository.trashedFolders().isEmpty)
        #expect(emptied.changeIds.isEmpty)
    }

    @Test("비우기를 기다리는 동안 칸의 사진을 낱장으로 모두 복구하면 0장이 되어도 칸을 빼지 않고 비우기 표시를 잊어야 한다")
    func restoringAllPhotosCancelsCellClear() async throws {
        let clock = TestClock(try Date("2027-03-01T03:00:00Z", strategy: .iso8601))
        let repository = MockPhotoRepository(library: try .load(), now: { [clock] in clock.now })
        try await Self.trashJeju(in: repository)
        let cell = try #require(try await load(repository).folders.first)
        for batch in Self.chunks(cell.photos) {
            _ = try await repository.purgePhotos(PurgeTarget(photos: batch).deletedAtById, confirmedCount: batch.count)
        }
        emptied.add([cell])

        for batch in Self.chunks(cell.photos) {
            _ = try await repository.restorePhotos(Set(batch.map(\.id)), confirmedCount: batch.count, changeId: PhotoChange.newId())
        }
        let clearer = clearer(repository)
        let trash = try await loadAndClear(repository, with: clearer)

        let kept = try #require(trash.folders.first)
        #expect(kept.folder.photoCount == 0)
        #expect(emptied.changeIds.isEmpty)
        #expect(clearer.unclearedIds.isEmpty)
        // 24시간이 지나 다시 읽어도 빈 폴더 모양은 남는다.
        clock.advance(25 * 60 * 60)
        #expect(try await loadAndClear(repository, with: clearer).folders.count == 1)
    }

    @Test("사진 든 칸과 빈 칸을 섞어 비우면 확인 창이 빈 폴더 수를 말하고, 빈 칸은 바로, 사진 든 칸은 사진이 지워진 뒤에 빠져야 한다")
    func mixedPurgeNamesEmptyCells() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: repository)
        try await Self.trashJeju(in: repository)
        let shell = try await repository.createFolder(name: "빈 여행", parentId: nil)
        _ = try await repository.deleteFolder(shell.id, mode: .trash, confirmed: FolderCounts(photoCount: 0, folderCount: 1), changeId: PhotoChange.newId())
        let trash = try await load(repository, editor: editor)
        let jeju = try #require(trash.folder("folder-jeju"))
        let empty = try #require(trash.folder(shell.id))

        let form = PurgeForm(target: PurgeTarget(photos: jeju.photos), editor: editor, emptyFolderCount: 1)
        #expect(form.alert?.message == PurgeAlert.waitNote + "\n같이 고른 빈 폴더 1개는 바로 완전히 지워져요")
        #expect(PurgeForm(target: PurgeTarget(photos: jeju.photos), editor: editor).alert?.message == PurgeAlert.waitNote)

        #expect(await form.purge())
        emptied.add([jeju, empty])
        let clearer = clearer(repository)
        let after = try await loadAndClear(repository, with: clearer)
        #expect(after.folders.map(\.id) == ["folder-jeju"])
        #expect(emptied.changeIds == [jeju.folder.changeId])
    }

    @Test("휴지통을 읽는 것은 칸 빼기를 기다리지 않고, 겹친 빼기는 한 번만 보내며, 이미 없는 칸은 조용히 잊어야 한다")
    func clearRunsAfterLoadOnce() async throws {
        let base = MockPhotoRepository(library: try .load())
        let repository = ScriptedRepository(base: base)
        let shell = try await base.createFolder(name: "빈 여행", parentId: nil)
        _ = try await base.deleteFolder(shell.id, mode: .trash, confirmed: FolderCounts(photoCount: 0, folderCount: 1), changeId: PhotoChange.newId())
        let other = try await base.createFolder(name: "다른 빈 여행", parentId: nil)
        _ = try await base.deleteFolder(other.id, mode: .trash, confirmed: FolderCounts(photoCount: 0, folderCount: 1), changeId: PhotoChange.newId())
        let trash = try await load(repository)
        emptied.add(trash.folders)

        _ = try await load(repository)
        #expect(await repository.clearCalls.count == 0)

        // 다른 기기가 먼저 뺐다.
        try await base.clearTrashedFolder(other.id)
        let deleter = FolderDeleter(repository: repository)
        let clearer = clearer(repository, deleter: deleter)
        clearer.clear(in: trash)
        clearer.clear(in: trash)
        await clearer.untilIdle()

        #expect(await repository.clearCalls.count == 2)
        #expect(clearer.unclearedIds.isEmpty)
        #expect(emptied.changeIds.isEmpty)
        #expect(deleter.changeCount == 1)
        #expect(try await load(repository).folders.isEmpty)
    }

    @Test("칸을 빼지 못하면 칸을 두고 알린 뒤, 다음 읽기에서 다시 보내야 한다")
    func failedClearIsRetried() async throws {
        let base = MockPhotoRepository(library: try .load())
        var repository = ScriptedRepository(base: base)
        repository.failingClears = 1
        let shell = try await base.createFolder(name: "빈 여행", parentId: nil)
        _ = try await base.deleteFolder(shell.id, mode: .trash, confirmed: FolderCounts(photoCount: 0, folderCount: 1), changeId: PhotoChange.newId())
        let trash = try await load(repository)
        emptied.add(trash.folders)

        let clearer = clearer(repository)
        clearer.clear(in: trash)
        await clearer.untilIdle()
        #expect(clearer.unclearedIds == [shell.id])

        #expect(try await loadAndClear(repository, with: clearer).folders.isEmpty)
        #expect(clearer.unclearedIds.isEmpty)
    }

    private static func chunks(_ photos: [TrashedPhoto]) -> [[TrashedPhoto]] {
        stride(from: 0, to: photos.count, by: 25).map { Array(photos[$0..<min($0 + 25, photos.count)]) }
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
        #expect(EmptyTrashFolderPurge(cells: [cell]).title == "2026.10 제주 폴더를 완전히 지울까요?")
    }
}

/// 폴더 칸 복구의 서버 답(api/src/routes/folders.ts "POST /folders/:id/restore")을 앱이 어떻게 알리는지.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TrashFolderHTTPTests {
    private static let jeju = TrashFolderCell(
        folder: TrashedFolder(
            id: "folder-jeju", name: "2026.10 제주", parentId: "folder-travel", deletedAt: .now, changeId: "trash-1",
            folderCount: 3, photoCount: 27
        ),
        photos: []
    )

    @Test("지우는 중인 사진이 있다는 409 photo_purging은 그 이유로, 다른 위 폴더로 간 답은 그 폴더 이름과 지워진 장 수로 알려야 한다")
    func purgingAndMovedReplies() async throws {
        let seed = try SeedServer()
        let posts = HitCount()
        let host = FakeServer.start { [seed] request in
            guard request.httpMethod == "POST" else { return seed.reply(request, revision: "r1") }
            posts.add()
            if posts.value == 1 { return .json(409, #"{"error":"photo_purging","photo_ids":["photo-1"]}"#) }
            let changeId = request.json["change_id"] as? String ?? ""
            return .json(200, #"{"change_id":"\#(changeId)","folder_id":"folder-jeju","photo_count":25,"folder_count":3,"parent_id":"folder-keep","name":"2026.10 제주","purged_count":2}"#)
        }
        let restorer = TrashFolderRestorer(repository: makeRepository(host: host), deleter: FolderDeleter(repository: MockPhotoRepository(library: try .load())))

        restorer.restore([Self.jeju])
        await restorer.untilIdle()
        let failure = try #require(restorer.failures.first)
        #expect(failure.reason == .purging)
        #expect(failure.message == "완전히 지우는 중인 사진이 있어 2026.10 제주 폴더를 복구하지 않았어요")

        restorer.close(failure)
        restorer.restore([Self.jeju])
        await restorer.untilIdle()
        let batch = restorer.latestBatch
        #expect(batch.summary == "원래 위 폴더가 없어 2026.10 제주 폴더를 간직 폴더 안에 복구했어요. 사진 2장은 이미 완전히 지워졌어요")
        #expect(batch.undoPrompt(in: restorer).count == 25)
        let request = try #require(FakeServer.requests(host).last { $0.httpMethod == "POST" })
        #expect(request.url?.path == "/folders/folder-jeju/restore")
        // 확인받는 장 수는 화면에 보인 칸의 사진 수다(`TrashFolderCell.counts`). 이 칸은 사진 없이 만들었다.
        #expect(request.json["confirmed_photo_count"] as? Int == 0)
        #expect(request.json["confirmed_folder_count"] as? Int == 3)
    }

    @Test("복구의 답을 잃으면 \"다시 복구\"가 같은 change_id로 보내고, 서버가 한 번만 복구한 답을 알림으로 보여야 한다")
    func lostAnswerIsResentWithSameChangeId() async throws {
        let seed = try SeedServer()
        let isUp = HitCount()
        let host = FakeServer.start { [seed] request in
            guard request.httpMethod == "POST" else { return seed.reply(request, revision: "r1") }
            // 서버는 저장했지만 답이 오지 않는다.
            if isUp.value == 0 { return .drop(.networkConnectionLost) }
            let changeId = request.json["change_id"] as? String ?? ""
            return .json(200, #"{"change_id":"\#(changeId)","folder_id":"folder-jeju","photo_count":27,"folder_count":3,"parent_id":"folder-travel","name":"2026.10 제주","purged_count":0}"#)
        }
        let restorer = TrashFolderRestorer(repository: makeRepository(host: host), deleter: FolderDeleter(repository: MockPhotoRepository(library: try .load())))

        restorer.restore([Self.jeju])
        await restorer.untilIdle()
        let failure = try #require(restorer.failures.first)
        #expect(failure.reason == .unknown)
        #expect(failure.message == "2026.10 제주 폴더를 복구했는지 확인하지 못했어요")

        isUp.add()
        restorer.retry(failure)
        await restorer.untilIdle()

        #expect(restorer.failures.isEmpty)
        #expect(restorer.latestBatch.summary == "2026.10 제주 폴더를 복구했어요")
        let changeIds = FakeServer.requests(host).filter { $0.httpMethod == "POST" }.map { $0.json["change_id"] as? String }
        #expect(changeIds.count >= 2)
        #expect(Set(changeIds) == [failure.request.changeId])
    }
}
