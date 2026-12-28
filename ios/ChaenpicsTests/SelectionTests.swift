import Foundation
import Testing
import UIKit
@testable import Chaenpics

private let stackIds: Set<Photo.ID> = ["photo-45", "photo-46", "photo-47", "photo-48", "photo-49"]

@MainActor
private func detail(
    _ folderId: Folder.ID, of repository: any PhotoRepository, editor: PhotoEditor? = nil
) async throws -> Loader<FolderDetail> {
    let model = FolderDetailModel(folderId: folderId, repository: repository, editor: editor ?? PhotoEditor(repository: repository))
    await model.loader.load()
    return model.loader
}

private extension FolderDetail {
    func cells(_ filter: PhotoFilter = .init(), expanded: Set<SimilarGroup.ID> = []) -> [PhotoGridCell] {
        grid(filter: filter, expandedStackIds: expanded).cells
    }
}

private extension PhotoSelection {
    init(_ ids: [PhotoGridCell.ID], in cells: [PhotoGridCell]) {
        self.init()
        for id in ids { toggle(cells.first { $0.id == id }!) }
    }
}

/// 고른 칸에서 대상이 되는 사진을 뽑는 규칙.
@MainActor
struct PhotoSelectionTests {
    private let library: MockLibrary
    private let repository: MockPhotoRepository

    init() throws {
        library = try .load()
        repository = MockPhotoRepository(library: library)
    }

    @Test("접은 묶음과 사진 한 장을 골랐을 때, 묶음 안의 사진 전부가 대상이고 장 수와 용량에 들어가야 한다")
    func stackCountsEveryPhoto() async throws {
        let cells = try #require(await detail("folder-jeju-day2", of: repository).value).cells()
        var selection = PhotoSelection(["photo-54", "photo-46"], in: cells)
        let selected = selection.selected(in: cells)

        #expect(Set(selected.photos.map(\.id)) == stackIds.union(["photo-54"]))
        #expect(selected.cells.map(\.id) == ["photo-54", "photo-46"], "고른 순서다. 내보내기가 이 순서로 파일을 넘긴다")
        let bytes = library.photos.filter { stackIds.contains($0.id) || $0.id == "photo-54" }.reduce(0) { $0 + $1.bytes }
        #expect(selected.summary == "6장 선택 · \(bytes.byteText)")

        selection.toggle(try #require(cells.first { $0.id == "photo-54" }))
        #expect(selection.selected(in: cells).cells.map(\.id) == ["photo-46"])
        selection.toggle(try #require(cells.first { $0.id == "photo-46" }))
        #expect(selection.photoIds.isEmpty)
        #expect(selection.selected(in: cells).summary == "0장 선택")
    }

    @Test("칸을 꾹 눌렀을 때, 고르는 중이 아니면 그 칸만 고른 채 시작하고 고르는 중이면 그 칸을 더하되 이미 고른 칸은 빼지 않아야 한다")
    func longPressSelects() async throws {
        let cells = try #require(await detail("folder-jeju-day2", of: repository).value).cells()
        let (photo, stack) = (try #require(cells.first { $0.id == "photo-54" }), try #require(cells.first { $0.id == "photo-46" }))

        let started = PhotoSelection.selecting(stack, in: nil)
        #expect(Set(started.photoIds) == stackIds)
        #expect(started.selected(in: cells).cells.map(\.id) == ["photo-46"])

        let added = PhotoSelection.selecting(photo, in: started)
        #expect(added.selected(in: cells).cells.map(\.id) == ["photo-46", "photo-54"])
        #expect(PhotoSelection.selecting(stack, in: added) == added)

        // 고르기를 막 시작해 아무것도 고르지 않은 채여도 누른 칸이 들어간다.
        #expect(PhotoSelection.selecting(photo, in: PhotoSelection()).selected(in: cells).cells.map(\.id) == ["photo-54"])
    }

    @Test("태그로 거른 채 묶음을 골랐을 때, 걸러져 안 보이는 사진은 대상이 아니고 하위 폴더에서 나온 사진은 대상이어야 한다")
    func filteredStackTargetsShownPhotos() async throws {
        var library = library
        library.photoTags += ["photo-47", "photo-48"].map { PhotoTag(photoId: $0, tagId: "tag-mom") }
        let jeju = try #require(await detail("folder-jeju", of: MockPhotoRepository(library: library)).value)
        let cells = jeju.cells(.init(tagIds: ["tag-mom"]))
        let selection = PhotoSelection(cells.map(\.id), in: cells)

        #expect(cells.contains { $0.id == "photo-48" && $0.photos.count == 2 })
        let expected = jeju.items.filter { $0.tagIds.contains("tag-mom") }.map(\.photo.id)
        #expect(expected.contains("photo-30") && expected.contains("photo-34"))
        #expect(Set(selection.photoIds) == Set(expected))
        #expect(selection.selected(in: cells).photos.count == jeju.grid(filter: .init(tagIds: ["tag-mom"]), expandedStackIds: []).photoCount)
    }

    @Test("고른 뒤 거르기를 바꿨을 때, 안 보이는 사진과 일부만 고른 묶음은 빠지고 거르기를 풀어도 돌아오지 않아야 한다")
    func hiddenPhotosLeaveSelection() async throws {
        let dayTwo = try #require(await detail("folder-jeju-day2", of: repository).value)
        let all = dayTwo.cells()
        var selection = PhotoSelection(["photo-54", "photo-46"], in: all)

        // 즐겨찾기로 거르면 묶음의 대표 사진 한 장만 보인다.
        let favorites = dayTwo.cells(.init(favoritesOnly: true))
        #expect(selection.selected(in: favorites).photos.map(\.id) == ["photo-46"])
        selection.limit(to: favorites)
        #expect(selection.photoIds == ["photo-46"])

        // 거르기를 풀면 한 칸에 다섯 장이다. 한 장만 고른 묶음은 고른 것으로 보이지도, 대상이 되지도 않는다.
        #expect(selection.selected(in: all).cells.isEmpty)
        selection.limit(to: all)
        #expect(selection.photoIds.isEmpty)
    }

    @Test("고른 사진이 휴지통으로 갔거나 묶음에 새 사진이 들어왔을 때, 고르지 않은 사진이 대상에 들어오지 않아야 한다")
    func reloadedListDropsPhotos() async throws {
        let dayTwo = try #require(await detail("folder-jeju-day2", of: repository).value)
        let selection = PhotoSelection(["photo-54", "photo-46"], in: dayTwo.cells())

        var trashed = library
        trashed.photos.removeAll { $0.id == "photo-54" || $0.id == "photo-47" }
        let afterTrash = try #require(await detail("folder-jeju-day2", of: MockPhotoRepository(library: trashed)).value)
        #expect(Set(selection.selected(in: afterTrash.cells()).photos.map(\.id)) == stackIds.subtracting(["photo-47"]))

        var grown = library
        grown.photos.append(try #require(library.photos.first { $0.id == "photo-45" }).changing(id: "photo-new", [:]))
        let members = library.similarMembers + [SimilarMember(groupId: "group-1", photoId: "photo-new", distance: 0, keep: false)]
        let afterImport = try FolderDetail(
            folderId: "folder-jeju-day2", folders: grown.folders, photos: grown.photos, tags: grown.tags,
            photoTags: grown.photoTags, similarGroups: grown.similarGroups, similarMembers: members, inboxId: "folder-inbox"
        )
        #expect(selection.selected(in: afterImport.cells()).photos.map(\.id) == ["photo-54"])
    }

    @Test("드래그했을 때, 지나간 칸이 시작한 칸과 같게 바뀌고 손가락이 돌아오면 지나간 칸은 원래대로여야 한다")
    func dragSelectsRange() async throws {
        let cells = try #require(await detail("folder-inbox", of: repository).value).cells()
        let ids = cells.map(\.id)
        var selection = PhotoSelection([ids[4]], in: cells)

        selection.drag(from: ids[1], to: ids[5], in: cells)
        #expect(Set(selection.photoIds) == Set(ids[1...5]))
        selection.drag(from: ids[1], to: ids[2], in: cells)
        #expect(selection.photoIds == [ids[4], ids[1], ids[2]])
        selection.endDrag()

        // 고른 칸에서 시작하면 뺀다.
        selection.drag(from: ids[4], to: ids[2], in: cells)
        #expect(selection.photoIds == [ids[1]])
        selection.endDrag()
        selection.drag(from: ids[3], to: ids[0], in: cells)
        #expect(selection.photoIds == [ids[1], ids[3], ids[2], ids[0]])
    }

    @Test("고른 칸에서 드래그를 시작했을 때, 움직일 때마다 안 보이는 사진을 잊어도 지나간 칸이 빠지기만 해야 한다")
    func dragFromSelectedCellOnlyRemoves() async throws {
        let cells = try #require(await detail("folder-inbox", of: repository).value).cells()
        let ids = cells.map(\.id)
        var selection = PhotoSelection([ids[0], ids[4]], in: cells)

        for current in [0, 1, 2, 1] {
            selection.drag(from: ids[0], to: ids[current], in: cells)
            selection.limit(to: cells)
            #expect(selection.photoIds == [ids[4]], "\(current)번째 칸")
        }
    }

    @Test("꾹 누른 손가락을 떼지 않고 끌었을 때, 누른 칸부터 지금 칸까지 골라지고 되돌아오면 그만큼 빠져야 한다")
    func pressThenDragSelectsRange() async throws {
        let cells = try #require(await detail("folder-inbox", of: repository).value).cells()
        let ids = cells.map(\.id)
        var selection = PhotoSelection.pressing(cells[1], in: nil)
        #expect(selection.photoIds == [ids[1]])

        selection.drag(from: ids[1], to: ids[4], in: cells)
        #expect(selection.photoIds == Array(ids[1...4]))
        #expect(selection.hasDragged(to: ids[4]))
        selection.drag(from: ids[1], to: ids[2], in: cells)
        #expect(selection.photoIds == Array(ids[1...2]))
        // 위로 되돌아가면 누른 칸 위쪽이 시작한 칸부터 차례로 골라진다.
        selection.drag(from: ids[1], to: ids[0], in: cells)
        #expect(selection.photoIds == [ids[1], ids[0]])
        selection.endDrag()
        #expect(selection.dragStartId(in: cells) == nil)
    }

    @Test("이미 고른 칸을 꾹 눌렀을 때, 떼면 그대로 남고 끌면 지나간 칸이 빠져야 한다")
    func pressOnSelectedCellRemovesWhileDragging() async throws {
        let cells = try #require(await detail("folder-inbox", of: repository).value).cells()
        let ids = cells.map(\.id)
        let before = PhotoSelection([ids[0], ids[1], ids[2], ids[3]], in: cells)

        var pressed = PhotoSelection.pressing(cells[1], in: before)
        pressed.endDrag()
        #expect(pressed.photoIds == before.photoIds, "꾹 누르기만 하면 빼지 않는다")

        var dragged = PhotoSelection.pressing(cells[1], in: before)
        dragged.drag(from: ids[1], to: ids[2], in: cells)
        #expect(dragged.photoIds == [ids[0], ids[3]])
    }

    @Test("멀리 끌어 시작한 칸을 자리로 찾을 수 없게 됐을 때, 처음 알아들은 칸부터 계속 골라야 한다")
    func dragKeepsFirstStart() async throws {
        let cells = try #require(await detail("folder-inbox", of: repository).value).cells()
        let ids = cells.map(\.id)
        var selection = PhotoSelection.pressing(cells[0], in: nil)
        selection.drag(from: ids[0], to: ids[2], in: cells)
        // 시작한 칸이 그려지지 않아 화면이 다른 칸을 시작으로 넘겨도 처음 칸을 쓴다.
        selection.drag(from: ids[2], to: ids[5], in: cells)
        #expect(selection.photoIds == Array(ids[0...5]))
    }

    @Test("드래그하는 중에 사진이 안 보이게 됐을 때, 이어서 움직여도 다시 골라지지 않아야 한다")
    func dragForgetsHiddenPhotos() async throws {
        let cells = try #require(await detail("folder-inbox", of: repository).value).cells()
        let ids = cells.map(\.id)
        var selection = PhotoSelection([ids[0], ids[4], ids[5]], in: cells)
        selection.drag(from: ids[0], to: ids[4], in: cells)

        // 4번째는 드래그로 빠진 채, 5번째는 고른 채 안 보이게 된다.
        let shown = Array(cells[..<4])
        selection.limit(to: shown)
        selection.drag(from: ids[0], to: ids[1], in: shown)
        selection.endDrag()
        #expect(selection.photoIds.isEmpty)
    }
}

/// 고른 사진을 바꾸고 되돌리는 일이 저장소와 화면의 값을 정확히 바꾸는지.
@MainActor
struct BatchEditTests {
    private let library: MockLibrary
    private let base: MockPhotoRepository
    /// 묶음 다섯 장과 다른 폴더의 즐겨찾기 한 장.
    private let pickedIds = stackIds.union(["photo-40"])

    init() throws {
        library = try .load()
        base = MockPhotoRepository(library: library)
    }

    private func picked(_ ids: Set<Photo.ID>) -> [Photo] { library.photos.filter { ids.contains($0.id) } }

    private func trash(_ ids: Set<Photo.ID>) -> BatchTarget { BatchTarget(action: .trash, photos: picked(ids)) }

    @Test("휴지통으로 보냈다가 되돌렸을 때, 고른 사진만 빠지고 모두 그대로 돌아오며 떠 있던 화면도 같은 값이어야 한다")
    func trashesAndRestores() async throws {
        let editor = PhotoEditor(repository: base)
        let home = FolderHomeModel(repository: base, editor: editor).loader
        await home.load()
        let dayTwo = try await detail("folder-jeju-day2", of: base, editor: editor)
        let info = PhotoLibrary.loader(repository: base, editor: editor)
        await info.load()
        let before = try await base.allPhotos()

        let form = BatchForm(target: trash(pickedIds), editor: editor)
        #expect(form.target.detail == "고른 사진 6장을 휴지통으로 보내요. 30일이 지나면 원본까지 완전히 지워져요")
        #expect(await form.save())
        #expect(try await base.allPhotos() == before.filter { !pickedIds.contains($0.id) })
        for id in pickedIds { #expect(try await base.photo(id: id).deletedAt != nil) }
        home.applySavedEdits()
        dayTwo.applySavedEdits()
        info.applySavedEdits()
        #expect(home.value?.photoCount == 54)
        #expect(dayTwo.value?.photoCount == 6)
        #expect(info.value?.info(of: "photo-40") == nil)
        #expect(info.value?.info(of: "photo-41")?.roll?.photoIds == rollIds.subtracting(["photo-40"]))

        let change = try #require(editor.batchChanges.last)
        #expect(change.count == 6 && change.summary == "사진 6장을 휴지통으로 보냈어요")
        try await editor.undo(change)
        #expect(try await base.allPhotos() == before)
        #expect(editor.batchChanges.isEmpty)
        home.applySavedEdits()
        dayTwo.applySavedEdits()
        info.applySavedEdits()
        #expect(home.value?.photoCount == 60)
        #expect(dayTwo.value?.cells().first { $0.id == "photo-46" }?.photos.count == 5)
        #expect(info.value?.info(of: "photo-41")?.roll?.photoIds == rollIds)
        for photo in before { #expect(info.value?.info(of: photo.id)?.photo == photo) }
    }

    @Test("폴더의 대표 사진을 휴지통으로 보냈을 때, 홈의 카드에는 폴더의 다른 사진이 나와야 한다")
    func trashedCoverIsReplaced() async throws {
        let editor = PhotoEditor(repository: base)
        let home = FolderHomeModel(repository: base, editor: editor).loader
        await home.load()
        let covers = { home.value?.cards.first { $0.id == "folder-keep" }?.coverPhotoIds }
        #expect(covers()?.first == "photo-56")

        #expect(await BatchForm(target: trash(["photo-56"]), editor: editor).save())
        home.applySavedEdits()
        #expect(covers() == ["photo-55", "photo-57", "photo-58"])
        await home.load()
        #expect(covers() == ["photo-55", "photo-57", "photo-58"])
    }

    @Test("일부만 즐겨찾기인 사진을 골랐을 때, 꺼진 사진만 켜고 되돌리면 원래 켜져 있던 사진은 그대로여야 한다")
    func favoritesChangeOnlyDifferentPhotos() async throws {
        let editor = PhotoEditor(repository: base)
        let before = try await base.allPhotos()
        let form = BatchForm(target: .favorites(of: picked(pickedIds)), editor: editor)
        #expect(form.target.detail == "고른 사진 6장 중 4장을 즐겨찾기에 넣어요. 2장은 이미 들어 있어요")
        #expect(form.target.confirmTitle == "4장 즐겨찾기에 넣기")
        #expect(await form.save())
        for (old, new) in zip(before, try await base.allPhotos()) {
            var expected = old
            if pickedIds.contains(old.id) { expected.favorite = true }
            #expect(new == expected)
        }

        // 원래 켜져 있던 사진은 기록에 없어서, 나중에 바꿔도 되돌리기를 막지 않는다.
        try await editor.save(PhotoEdits(favorite: false), for: "photo-40")
        let change = try #require(editor.batchChanges.last)
        #expect(change.count == 4)
        try await editor.undo(change)
        for (old, new) in zip(before, try await base.allPhotos()) where old.id != "photo-40" { #expect(new == old) }
        #expect(try await !base.photo(id: "photo-40").favorite)
    }

    @Test("모두 즐겨찾기인 사진을 골랐을 때만, 모두 꺼야 한다")
    func favoritesTurnOffWhenAllOn() {
        let allOn = BatchTarget.favorites(of: picked(["photo-40", "photo-46"]))
        #expect(allOn.action == .favorite(false) && allOn.changingPhotos.count == 2)
        #expect(allOn.detail == "고른 사진 2장을 즐겨찾기에서 빼요")
        #expect(BatchTarget.favorites(of: picked(["photo-40", "photo-41"])).action == .favorite(true))
    }

    @Test("바꾼 뒤 한 장이 또 바뀌었을 때, 하나도 되돌리지 않고 그 사진을 알리며 되돌릴 기록은 남아야 한다")
    func laterChangeStopsUndo() async throws {
        let editor = PhotoEditor(repository: base)
        #expect(await BatchForm(target: .favorites(of: picked(["photo-41", "photo-43"])), editor: editor).save())
        try await editor.save(PhotoEdits(favorite: false), for: "photo-43")
        let before = try await base.allPhotos()
        let change = try #require(editor.batchChanges.last)

        let form = UndoForm(laterChange: change.laterChange)
        #expect(await form.undo(with: { try await editor.undo(change) }, fileName: { change.fileNames[$0] }) == false)
        let fileName = try #require(library.photos.first { $0.id == "photo-43" }).fileName
        #expect(form.errorMessage == "그 뒤에 즐겨찾기를 또 바꾼 사진이 1장 있어 하나도 되돌리지 않았어요\n\(fileName)")
        #expect(try await base.allPhotos() == before)
        #expect(editor.batchChanges == [change])
    }

    @Test("확인하는 사이에 고른 사진 한 장이 휴지통으로 갔을 때, 아무것도 바꾸지 않고 새 장 수를 다시 확인받아야 한다")
    func changedTargetNeedsNewConfirmation() async throws {
        let editor = PhotoEditor(repository: base)
        let form = BatchForm(target: trash(pickedIds), editor: editor)
        _ = try await base.trashPhotos(["photo-45"], confirmedCount: nil, changeId: "other")
        let before = try await base.allPhotos()

        #expect(await form.save() == false)
        #expect(form.errorMessage == "고른 사진이 6장에서 5장으로 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요")
        // 같은 곳을 이어서 눌러도 새 장 수를 보기 전에는 저장하지 않는다.
        #expect(await form.save() == false)
        #expect(try await base.allPhotos() == before && editor.batchChanges.isEmpty)

        form.confirmAgain()
        #expect(form.target.confirmTitle == "5장 휴지통으로 보내기")
        #expect(await form.save())
        #expect(editor.batchChanges.last?.count == 5)
        #expect(try await base.allPhotos() == before.filter { !pickedIds.contains($0.id) })

        let empty = BatchForm(target: trash(["photo-45"]), editor: editor)
        #expect(await empty.save() == false)
        #expect(empty.errorMessage == "고른 사진이 모두 이미 휴지통에 있어요" && !empty.hasPhotosToChange)
        empty.confirmAgain()
        #expect(!empty.isConfirming)
    }

    @Test("확인하는 사이에 즐겨찾기가 달라졌을 때, 켜려던 것을 끄는 것으로 바꾸지 않고 다시 확인받아야 한다")
    func changedFavoritesKeepDirection() async throws {
        let editor = PhotoEditor(repository: base)
        let form = BatchForm(target: .favorites(of: picked(["photo-41", "photo-43"])), editor: editor)
        _ = try await base.editPhotos(["photo-41": PhotoEdits(favorite: true)], confirmedCount: nil)
        #expect(await form.save() == false)
        #expect(form.target.changingIds == ["photo-43"])
        #expect(form.errorMessage == "그 사이에 즐겨찾기가 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요")

        _ = try await base.editPhotos(["photo-43": PhotoEdits(favorite: true)], confirmedCount: nil)
        form.confirmAgain()
        #expect(await form.save() == false)
        #expect(form.errorMessage == "고른 사진이 모두 이미 즐겨찾기에 있어요" && !form.hasPhotosToChange)
        #expect(form.target.action == .favorite(true))
    }

    @Test("저장됐는데 응답만 받지 못했을 때, 다시 눌러도 한 번만 바뀌고 되돌릴 수 있어야 한다", arguments: [true, false])
    func lostResponseIsReplayed(isTrash: Bool) async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let before = try await base.allPhotos()
        let form = BatchForm(target: isTrash ? trash(pickedIds) : .favorites(of: picked(pickedIds)), editor: editor)

        #expect(await form.save() == false)
        #expect(form.isUncertain && form.isConfirming)
        #expect(await form.save())
        #expect(!form.isUncertain)
        #expect(editor.batchChanges.map(\.count) == [isTrash ? 6 : 4])
        try await editor.undo(try #require(editor.batchChanges.last))
        #expect(try await base.allPhotos() == before)
    }

    @Test("읽지 못해 보내지도 않았을 때, 다시 누르면 지금 값과 다시 맞춰 봐야 한다")
    func failedCheckIsNotUncertain() async throws {
        let base = MockPhotoRepository(library: library, trouble: .init(failedReadCount: 1))
        let form = BatchForm(target: trash(pickedIds), editor: PhotoEditor(repository: base))
        #expect(await form.save() == false)
        #expect(!form.isUncertain && form.errorMessage == "휴지통으로 보내지 못했어요. 다시 시도해 주세요")
        _ = try await base.trashPhotos(["photo-45"], confirmedCount: nil, changeId: "other")
        #expect(await form.save() == false)
        #expect(form.target.photos.count == 5)
    }

    @Test("저장하는 중이거나 저장한 뒤에 다시 눌렀을 때, 한 번만 보내야 한다", .timeLimit(.minutes(1)))
    func savesOnce() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let form = BatchForm(target: trash(pickedIds), editor: editor)
        let saving = Task { await form.save() }
        await repository.editGate.waitForCalls(1)
        #expect(form.isSaving)
        #expect(await form.save() == false)
        await repository.editGate.open(1)
        #expect(await saving.value)
        #expect(await form.save() == false)
        #expect(await repository.editCalls.count == 1)
        #expect(editor.batchChanges.count == 1)
    }

    @Test("사진 화면에서 누른 별이 아직 저장되는 중일 때, 그 저장이 끝난 값으로 맞춰 본 뒤에 바꿔야 한다", .timeLimit(.minutes(1)))
    func waitsForSavingFavorite() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .wait : .normal })
        let editor = PhotoEditor(repository: repository)
        editor.setFavorite(true, for: "photo-41")
        await repository.editGate.waitForCalls(1)
        let form = BatchForm(target: .favorites(of: picked(["photo-41", "photo-43"])), editor: editor)
        let saving = Task { await form.save() }
        try await waitUntil { form.isSaving }
        await repository.editGate.open(1)

        #expect(await saving.value == false)
        #expect(form.target.changingIds == ["photo-43"])
        #expect(await repository.editCalls.count == 1)
    }

    @Test("저장하지 못한 별이 남은 사진의 즐겨찾기를 한꺼번에 바꿨을 때, 예전에 고른 값을 다시 저장하지 않아야 한다")
    func batchReplacesFailedFavorite() async throws {
        let base = MockPhotoRepository(library: library, trouble: .init(failedEditCount: 1))
        let editor = PhotoEditor(repository: base)
        editor.setFavorite(false, for: "photo-41")
        try await waitUntil { editor.failedFavoriteIds == ["photo-41"] }
        #expect(await BatchForm(target: .favorites(of: picked(["photo-41", "photo-43"])), editor: editor).save())
        #expect(editor.failedFavoriteIds.isEmpty && editor.unsavedFavorites.isEmpty)
    }

    @Test("별을 끄지 못한 사진이 이미 즐겨찾기라 건너뛰었을 때도, 나중에 별을 다시 끄지 않아야 한다")
    func batchForgetsFailedFavoriteOfSkippedPhoto() async throws {
        let base = MockPhotoRepository(library: library, trouble: .init(failedEditCount: 1))
        let editor = PhotoEditor(repository: base)
        editor.setFavorite(false, for: "photo-40")
        try await waitUntil { editor.failedFavoriteIds == ["photo-40"] }
        #expect(await BatchForm(target: .favorites(of: picked(["photo-40", "photo-41"])), editor: editor).save())
        #expect(editor.failedFavoriteIds.isEmpty && editor.unsavedFavorites.isEmpty)
        #expect(try await base.photo(id: "photo-40").favorite)
    }

    @Test("되돌린 뒤 응답만 받지 못해 다시 눌렀을 때, 사진이 화면에 돌아오고 기록이 없어져야 한다")
    func lostUndoResponse() async throws {
        let repository = ScriptedRepository(base: base, undoStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let inbox = try await detail("folder-inbox", of: repository, editor: editor)
        #expect(await BatchForm(target: trash(["photo-01", "photo-02"]), editor: editor).save())
        let change = try #require(editor.batchChanges.last)
        await #expect(throws: URLError.self) { try await editor.undo(change) }
        try await editor.undo(change)
        inbox.applySavedEdits()
        #expect(inbox.value?.photoCount == 10 && editor.batchChanges.isEmpty)
    }
}

/// 고르는 화면이 상태에 따라 무엇을 보여주는지. 드래그와 이어지는 흐름은 `FolderUITests`에서 본다.
@MainActor
struct SelectionScreenTests {
    private static let photo = "사진, 2026.12.18 · 서울"
    private let library: MockLibrary

    init() throws { library = try .load() }

    private func folder(_ id: Folder.ID, _ repository: any PhotoRepository, editor: PhotoEditor) throws -> HostedScreen {
        try HostedScreen(FolderScreen(
            folder: try #require(library.folders.first { $0.id == id }), parents: [], repository: repository,
            editor: editor, open: { _ in Issue.record("고르는 중에 사진이 열렸다") }
        ), pushed: true)
    }

    @Test("고르는 중일 때, 고른 상태가 VoiceOver에 전달되고 버튼은 44pt 이상이어야 한다", .timeLimit(.minutes(1)))
    func selectionState() async throws {
        let repository = MockPhotoRepository(library: library)
        let screen = try folder("folder-jeju-day2", repository, editor: PhotoEditor(repository: repository))
        let stack = "묶음 5장, 사진, 2026.10.03 · 서귀포, 즐겨찾기"
        try await screen.find(stack)
        try await screen.tap("선택")
        try await screen.find("선택 취소")
        try await screen.find("0장 선택")
        let actions = [
            "고른 사진 이동", "고른 사진 태그", "고른 사진 즐겨찾기", "고른 사진 내보내기", "고른 사진 삭제", "고른 사진 날짜와 시간",
        ]
        for label in actions { #expect(screen.element(label)?.isEnabled == false) }

        try await screen.tap(stack)
        try await waitUntil { screen.element(stack)?.isSelected == true }
        try await screen.find("5장 선택 · 15.8MB")
        for label in actions { #expect(screen.element(label)?.isEnabled == true) }
        #expect(screen.barElement("선택 취소") != nil)
        for label in actions {
            let frame = try await screen.find(label).accessibilityFrame
            #expect(frame.height.rounded() >= 44 && frame.width.rounded() >= 44, "\(label) \(frame)")
        }
        // 거르면 보이는 한 장만 남고, 풀어도 묶음 전체가 다시 골라지지 않는다.
        try await screen.tap("즐겨찾기")
        try await screen.find("1장 선택 · 3.2MB")
        try await screen.tap("전체")
        try await screen.find("0장 선택")
        #expect(screen.element(stack)?.isSelected == false)
        try await screen.tap("선택 취소")
        try await screen.find("선택")
        #expect(!screen.exists("고른 사진 삭제"))
    }

    @Test("한 장의 즐겨찾기를 저장하지 못했을 때, 고른 사진이 남고 시트에서 이유를 보고 다시 저장할 수 있어야 한다", .timeLimit(.minutes(1)))
    func singleFavoriteFailure() async throws {
        let repository = MockPhotoRepository(library: library, trouble: .init(failedEditCount: 1))
        let editor = PhotoEditor(repository: repository)
        let screen = try folder("folder-inbox", repository, editor: editor)
        try await screen.find(Self.photo)
        try await screen.tap("선택")
        try await screen.find("선택 취소")
        try await screen.tap(Self.photo)
        try await screen.find("1장 선택 · 2.8MB")
        try await screen.tap("고른 사진 즐겨찾기")
        try await screen.find("즐겨찾기를 바꾸지 못했어요. 다시 시도해 주세요")
        try await screen.tap("1장 즐겨찾기에 넣기")
        try await screen.find("\(Self.photo), 즐겨찾기")
        try await screen.find("선택")
        #expect(editor.batchChanges.map(\.count) == [1])
    }

    @Test("고른 사진을 지울 때, 작은 확인 창에서 장 수를 확인하고 바깥을 누르면 아무것도 지우지 않아야 한다", .timeLimit(.minutes(1)))
    func trashConfirmsInBubble() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let screen = try folder("folder-inbox", repository, editor: editor)
        try await screen.find(Self.photo)
        try await screen.tap("선택")
        try await screen.find("선택 취소")
        try await screen.tap(Self.photo)
        try await screen.find("1장 선택 · 2.8MB")

        try await screen.tap("고른 사진 삭제")
        try await screen.find("사진 1장을 휴지통으로 보내요. 30일 동안 되돌릴 수 있어요.")
        try await screen.cancelDialog()
        #expect(editor.batchChanges.isEmpty)
        #expect(!screen.exists("휴지통으로 보내기"))

        try await screen.tap("고른 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        // 되돌리기 알림은 앱 맨 위(`RootView`)에 떠서 이 화면에는 없다. 지운 칸과 남은 변경 기록으로 본다.
        try await waitUntil { !screen.exists(Self.photo) }
        try await screen.find("선택")
        await editor.batchSender.untilIdle()
        #expect(editor.batchChanges.map(\.count) == [1])
    }

    @Test("확인 창에서 지운 뒤 서버의 답을 기다리는 동안, 고르기가 끝나고 사진이 빠져 다시 고를 수 있어야 한다", .timeLimit(.minutes(1)))
    func trashDoesNotWait() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: library), editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let screen = try folder("folder-inbox", repository, editor: editor)
        try await screen.find(Self.photo)
        try await screen.tap("선택")
        try await screen.find("선택 취소")
        try await screen.tap(Self.photo)
        try await screen.tap("고른 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        try await waitUntil { !screen.exists(Self.photo) }
        await repository.editGate.waitForCalls(1)
        // 답은 아직이다. 고르기가 끝나 다른 사진을 다시 고를 수 있고, 되돌리기는 서버에 들어간 뒤에만 생긴다.
        try await screen.find("선택")
        #expect(editor.batchChanges.isEmpty && editor.batchSender.waiting.count == 1)
        try await screen.tap("선택")
        try await screen.find("선택 취소")

        await repository.editGate.open(1)
        await editor.batchSender.untilIdle()
        #expect(editor.batchChanges.map(\.count) == [1])
        #expect(!screen.exists(Self.photo))
    }

    @Test("확인 창에서 지운 뒤 저장하지 못했을 때, 시트 없이 사진이 제자리로 돌아오고 알림의 다시 시도로 보내야 한다", .timeLimit(.minutes(1)))
    func trashFailureReturnsPhoto() async throws {
        let repository = MockPhotoRepository(library: library, trouble: .init(failedEditCount: 1))
        let editor = PhotoEditor(repository: repository)
        let screen = try folder("folder-inbox", repository, editor: editor)
        try await screen.find(Self.photo)
        try await screen.tap("선택")
        try await screen.find("선택 취소")
        try await screen.tap(Self.photo)
        try await screen.tap("고른 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        // 확인 창의 버튼은 창이 닫힌 뒤에 불려서, 누른 직후에는 아직 보내기 전일 수 있다.
        try await waitUntil { !editor.batchSender.failures.isEmpty }
        try await screen.find(Self.photo)
        #expect(!screen.exists("1장 휴지통으로 보내기"), "빈 반 높이 시트를 띄우지 않는다")
        let failure = try #require(editor.batchSender.failures.first)
        // 목데이터의 실패는 연결 끊김이라 보냈는지 모른다. 다시 물어 보니 휴지통에 없어 안 들어간 것으로 정하고 제자리에 돌아왔다.
        #expect(failure.failureMessage == "사진 1장을 삭제하지 못했어요" && editor.batchChanges.isEmpty)

        editor.batchSender.retry(failure)
        await editor.batchSender.untilIdle()
        try await waitUntil { !screen.exists(Self.photo) }
        #expect(editor.batchChanges.map(\.count) == [1] && editor.batchSender.failures.isEmpty)
    }

    /// 날짜마다 `days`의 장 수만큼 든 받은 편지함을 띄운다. 장소 이름은 "0번"부터 놓인 순서다.
    private func longInbox(
        days: [Int], favorites: Set<Int> = []
    ) async throws -> (screen: HostedScreen, area: SelectGestureArea.Area, scroll: UIScrollView, editor: PhotoEditor, repository: MockPhotoRepository) {
        var library = library
        let template = try #require(library.photos.first { $0.id == "photo-01" })
        library.photos = try days.enumerated().flatMap { day, count in
            try (0..<count).map { order in (day, order) }
        }.enumerated().map { index, place in
            let (day, order) = place
            return try template.changing(id: "day\(day)-\(order)", [
                "placeName": "\(index)번",
                "favorite": favorites.contains(index),
                "takenAtOriginal": template.takenAtOriginal.addingTimeInterval(Double(-day * 86_400 - order))
                    .timeIntervalSinceReferenceDate,
            ])
        }
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let screen = try folder("folder-inbox", repository, editor: editor)
        try await waitUntil { screen.element("선택")?.isEnabled == true }
        try await waitUntil { screen.window.descendant(SelectGestureArea.Area.self)?.pan.view != nil }
        let area = try #require(screen.window.descendant(SelectGestureArea.Area.self))
        return (screen, area, try #require(area.pan.view as? UIScrollView), editor, repository)
    }

    private func cell(_ index: Int, on screen: HostedScreen) -> NSObject? {
        screen.elements.first { $0.accessibilityLabel?.firstMatch(of: /사진, .* · (\d+)번/)?.1 == "\(index)" }
    }

    /// 꾹 누르기가 인식됐을 때 하는 일을 부른다. 손가락을 흉내 내지 않고 칸의 자리만 넘긴다.
    private func press(_ index: Int, on screen: HostedScreen, in area: SelectGestureArea.Area) throws {
        let action = area.pressed(try point(of: index, on: screen, in: area))
        try #require(action != nil)
        action?()
    }

    private func glide(_ scroll: UIScrollView, to offset: CGFloat) async throws {
        // 한 번에 옮기면 사이의 날짜가 화면에 나오지 않는다.
        while abs(scroll.contentOffset.y - offset) > 1 {
            scroll.contentOffset.y += max(-60, min(60, offset - scroll.contentOffset.y))
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    private func point(of index: Int, on screen: HostedScreen, in area: UIView) throws -> CGPoint {
        let frame = try #require(cell(index, on: screen)).accessibilityFrame
        return area.convert(CGPoint(x: frame.midX, y: frame.midY), from: nil)
    }

    @Test("긴 폴더를 내렸다가 맨 위로 돌아왔을 때, 첫 줄을 끌어 고를 수 있고 사진이 없는 곳의 터치는 막지 않아야 한다", .timeLimit(.minutes(1)))
    func dragAfterScrollingBack() async throws {
        let (screen, area, scroll, _, _) = try await longInbox(days: Array(repeating: 3, count: 20))
        try await screen.tap("선택")
        try await screen.find("선택 취소")
        let top = scroll.contentOffset.y
        try await glide(scroll, to: 2_000)
        #expect(cell(0, on: screen) == nil)
        try await glide(scroll, to: top)
        try await waitUntil { cell(0, on: screen) != nil && cell(2, on: screen) != nil }

        let start = try point(of: 0, on: screen, in: area)
        area.changed(start, try point(of: 2, on: screen, in: area))
        area.ended()
        try await screen.find("3장 선택 · 8.4MB")
        #expect(area.hitTest(start, with: nil) == nil)
    }

    @Test("받은 편지함에서 칸을 꾹 눌렀을 때, 고르기가 시작되고 누른 칸만 골라져야 한다. 칸이 없는 곳은 인식하지 않아야 한다", .timeLimit(.minutes(1)))
    func longPressStartsSelecting() async throws {
        let (screen, area, _, _, _) = try await longInbox(days: [3, 3])
        try await waitUntil { cell(1, on: screen) != nil }
        #expect(area.pressed(CGPoint(x: 1, y: -50)) == nil)

        try press(1, on: screen, in: area)
        try await screen.find("선택 취소")
        try await screen.find("1장 선택 · 2.8MB")
        try await waitUntil { cell(1, on: screen)?.accessibilityTraits.contains(.selected) == true }
        #expect(cell(0, on: screen)?.accessibilityTraits.contains(.selected) == false)

        // 고르는 중에 다시 꾹 누르면 더해지고, 이미 고른 칸은 그대로다.
        try press(0, on: screen, in: area)
        try press(1, on: screen, in: area)
        try await screen.find("2장 선택 · 5.6MB")
    }

    /// 화면 밖의 줄을 나중에 만들게 두면, 빠르게 돌아올 때 그 줄이 빈 채로 남을 때가 있었다.
    @Test("날짜의 마지막 줄만 화면에 남았을 때, 위로 나간 줄의 사진도 모두 만들어져 있어야 한다", .timeLimit(.minutes(1)))
    func rowsAboveStayBuilt() async throws {
        let (screen, _, scroll, _, _) = try await longInbox(days: Array(repeating: 9, count: 10))
        try await waitUntil { cell(8, on: screen) != nil }
        let lastRowTop = try #require(cell(6, on: screen)).accessibilityFrame.minY
        try await glide(scroll, to: scroll.contentOffset.y + lastRowTop - scroll.adjustedContentInset.top + 10)
        try await Task.sleep(for: .milliseconds(200))

        #expect((0..<9).filter { cell($0, on: screen) == nil } == [])
    }

    @Test("고른 사진을 드래그로 모두 빼다가 거르기를 바꿨을 때, 손을 떼고 거르기를 풀어도 뺀 사진이 다시 골라지지 않아야 한다", .timeLimit(.minutes(1)))
    func filterDuringRemovingDrag() async throws {
        let (screen, area, _, _, _) = try await longInbox(days: [3, 3], favorites: [1])
        try await screen.tap("선택")
        try await screen.find("선택 취소")
        try await waitUntil { cell(2, on: screen) != nil }
        let (first, last) = (try point(of: 0, on: screen, in: area), try point(of: 2, on: screen, in: area))
        area.changed(first, last)
        area.ended()
        try await screen.find("3장 선택 · 8.4MB")

        area.changed(first, last)
        try await screen.find("0장 선택")
        try await screen.tap("즐겨찾기")
        try await waitUntil { cell(0, on: screen) == nil }
        let remaining = try point(of: 1, on: screen, in: area)
        area.changed(remaining, remaining)
        area.ended()
        try await screen.tap("전체")
        try await waitUntil { cell(0, on: screen) != nil }
        try await Task.sleep(for: .milliseconds(100))
        #expect((0..<3).filter { cell($0, on: screen)?.isSelected == true } == [])
        #expect(screen.exists("0장 선택"))
    }

    /// 위쪽 날짜의 사진에 하는 일. 버리면 그 날짜만 짧아지고, 첫 날짜로 옮기면 두 날짜의 줄 수가 함께 바뀐다.
    enum EditAbove: CaseIterable { case trash, moveToFirstDay }

    @Test("긴 날짜를 지나 아래 날짜까지 내린 채 위쪽 날짜의 사진을 바꿨다가 되돌렸을 때, 화면이 멈추지 않고 접근성 요소를 다시 읽을 수 있어야 한다", .timeLimit(.minutes(1)), arguments: EditAbove.allCases)
    func editAboveWhileScrolled(edit: EditAbove) async throws {
        let (screen, _, scroll, editor, repository) = try await longInbox(days: [3, 24, 60])
        // 첫 날짜 한 줄, 둘째 날짜 여덟 줄을 지나 셋째 날짜로 여섯 줄 들어간다.
        try await glide(scroll, to: scroll.contentOffset.y + CGFloat(1 + 8 + 6) * 128 + 100)
        try await Task.sleep(for: .milliseconds(150))
        _ = screen.elements.count

        let photo = try await repository.photo(id: "day1-2")
        let firstDay = try await repository.photo(id: "day0-0").localClock
        let action: BatchTarget.Action = switch edit {
        case .trash: .trash
        case .moveToFirstDay: .day(firstDay)
        }
        #expect(await BatchForm(target: BatchTarget(action: action, photos: [photo]), editor: editor).save())
        try await Task.sleep(for: .milliseconds(500))
        _ = screen.elements.count
        try await editor.undo(try #require(editor.batchChanges.last))
        try await Task.sleep(for: .milliseconds(500))
        #expect(!screen.elements.isEmpty)
    }
}
