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
}

/// 어떤 사진에 어떤 폴더를 추천하는지.
struct FolderRecommendationTests {
    private let library: MockLibrary

    init() throws { library = try .load() }

    private func recommend(_ photos: [Photo], extraFolders: [Folder] = [], folders: [Folder]? = nil) -> FolderRecommendation? {
        FolderRecommendation(for: photos, in: FolderTree(
            folders: (folders ?? library.folders) + extraFolders, photos: library.photos
        ))
    }

    @Test("모두 스크린샷이나 화면 녹화일 때만, 아카이브를 추천해야 한다")
    func capturesGoToArchive() throws {
        let screenshot = try library.photo("photo-05")
        let recording = try library.photo("photo-17").changing(id: "new", ["folderId": "folder-inbox"])
        #expect(recommend([screenshot])?.folder.id == "folder-archive")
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
        #expect(recommend(photos)?.folder.id == "folder-jeju")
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
        #expect(recommend([aewol, try library.photo("photo-29")])?.folder.id == "folder-jeju")

        let jeju = try library.inboxPhoto("b", day: "2026-10-02", place: "제주")
        let twin = Folder(
            id: "twin", parentId: "folder-travel", name: "2026.10 제주", sortOrder: 9, coverPhotoId: nil,
            offlinePinned: false, updatedAt: .now
        )
        #expect(recommend([jeju], extraFolders: [twin]) == nil)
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

    @Test("고른 사진이 모두 이미 그 폴더에 있을 때, 옮길 수 없고 그렇게 알려야 한다")
    func nothingToMove() async throws {
        let repository = ScriptedRepository(base: base)
        let screen = await open(["photo-55", "photo-56"], in: repository, from: "folder-keep")
        #expect(screen.form.origin == "지금: 간직")
        screen.form.toggle(try library.folder("folder-keep"))
        #expect(screen.form.batch?.hasPhotosToChange == false)
        #expect(screen.form.batch?.target.detail == "고른 사진 2장은 이미 간직 폴더에 있어요")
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

    @Test("고르는 사이에 한 장이 다른 폴더로 옮겨졌을 때, 아무것도 옮기지 않고 새 장 수를 다시 확인받아야 한다")
    func changedFolderNeedsNewConfirmation() async throws {
        let screen = await open(pickedIds)
        screen.form.toggle(try library.folder("folder-keep"))
        // 옮길 장 수는 그대로지만 되돌아갈 폴더가 사용자가 본 것과 다르다.
        _ = try await base.editPhotos(["photo-01": PhotoEdits(folderId: "folder-blog")], confirmedCount: nil)
        let before = try await base.allPhotos()
        #expect(await screen.form.move() == false)
        #expect(screen.form.errorMessage == "그 사이에 다른 폴더로 옮긴 사진이 있어서 아무것도 바꾸지 않았어요. 다시 확인해 주세요")
        #expect(await screen.form.move() == false)
        #expect(try await base.allPhotos() == before)
        #expect(screen.form.showsMoveBar && screen.form.canPick && !screen.form.canMove)

        // 다른 폴더를 골라도 방금 읽은 사진으로 센다.
        screen.form.toggle(try library.folder("folder-blog"))
        #expect(screen.form.batch?.target.detail == "고른 사진 4장 중 3장을 블로그 대기 폴더로 옮겨요. 1장은 이미 그 폴더에 있어요")
        #expect(await screen.form.move())
        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        #expect(try await base.allPhotos() == before)
    }

    @Test("고르는 사이에 한 장이 휴지통으로 갔을 때, 제목과 다른 폴더의 장 수에서도 빠져야 한다")
    func trashedPhotoLeavesForm() async throws {
        let screen = await open(pickedIds)
        screen.form.toggle(try library.folder("folder-keep"))
        _ = try await base.trashPhotos(["photo-01"], confirmedCount: nil, changeId: "other")
        #expect(await screen.form.move() == false)
        #expect(screen.form.title == "3장 옮기기")
        screen.form.batch?.confirmAgain()
        #expect(screen.form.batch?.target.confirmTitle == "2장 옮기기")
        #expect(await screen.form.move())
        #expect(try await folderIds(of: pickedIds) == ["photo-02": "folder-keep", "photo-40": "folder-keep", "photo-55": "folder-keep"])
        #expect(try await base.photo(id: "photo-01").folderId == "folder-inbox")
    }

    @Test("옮기는 중이거나 옮긴 뒤에 다른 폴더나 추천 폴더를 눌렀을 때, 처음 고른 폴더로 한 번만 옮겨야 한다", .timeLimit(.minutes(1)))
    func movesOnce() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let screen = await open(["photo-05"], in: repository)
        #expect(screen.form.recommendation?.folder.id == "folder-archive")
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

    @Test("옮기기 전에 다시 읽지 못했을 때, 잠금이 풀려 다른 폴더를 고르고 폴더를 만들어 옮길 수 있어야 한다")
    func failureUnlocks() async throws {
        let base = MockPhotoRepository(library: library, trouble: .init(readsBeforeFailure: 1, failedReadCount: 1))
        let form = await open(["photo-01"], in: base).form
        form.toggle(try library.folder("folder-keep"))
        #expect(await form.move() == false)
        #expect(!form.isSaving && form.canPick && form.canMove && form.canCreateFolder)
        form.toggle(try library.folder("folder-blog"))
        form.newFolder.name = "연사"
        #expect(await form.newFolder.save(with: form.createFolder))
        #expect(form.destination?.parentId == "folder-blog")
        #expect(await form.move())
        #expect(try await base.photo(id: "photo-01").folderId == form.destination?.id)
    }

    /// 화면이 다시 그려지기 전에 두 버튼을 이어 누른다. 간직을 고르고 새 폴더 이름을 적은 시트다.
    private func pressTogether(_ first: String, _ second: String) async throws -> (form: MoveForm, calls: Int) {
        let repository = ScriptedRepository(base: base)
        let opened = await open(["photo-01", "photo-02"], in: repository)
        opened.form.toggle(try library.folder("folder-keep"))
        opened.form.newFolder.name = "연사"
        let screen = try HostedScreen(MoveSheet(form: opened.form) {})
        try await screen.find("만들기")
        try await waitUntil { screen.element("만들기")?.isEnabled == true }
        // 제목도 "2장 옮기기"다.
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
        return (opened.form, await repository.editCalls.count)
    }

    @Test("옮기기와 다른 버튼을 같은 순간에 눌렀을 때, 누를 때 고른 폴더로 한 번만 옮기고 폴더를 만들지 않아야 한다",
          arguments: ["블로그 대기, 9장", "간직, 6장", "만들기"])
    func pressLocksMove(other: String) async throws {
        let result = try await pressTogether("2장 옮기기", other)
        #expect(try await folderIds(of: ["photo-01", "photo-02"]) == ["photo-01": "folder-keep", "photo-02": "folder-keep"])
        #expect(result.calls == 1 && result.form.destination?.id == "folder-keep")
        #expect(try await !base.folders().contains { $0.name == "연사" })
    }

    @Test("만들기와 다른 버튼을 같은 순간에 눌렀을 때, 누를 때 고른 폴더 안에 만들고 사진은 옮기지 않아야 한다",
          arguments: ["블로그 대기, 9장", "2장 옮기기"])
    func pressLocksCreation(other: String) async throws {
        let result = try await pressTogether("만들기", other)
        #expect(try await base.folders().filter { $0.name == "연사" }.map(\.parentId) == ["folder-keep"])
        #expect(result.form.destination?.name == "연사" && result.form.canPick && result.form.canMove)
        #expect(result.calls == 0)
        #expect(try await folderIds(of: ["photo-01"]) == ["photo-01": "folder-inbox"])
    }

    @Test("옮겼는데 응답만 받지 못했을 때, 다른 폴더를 고를 수 없고 다시 누르면 한 번만 옮겨지고 되돌릴 수 있어야 한다")
    func lostResponseKeepsDestination() async throws {
        let before = try await base.allPhotos()
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let screen = await open(pickedIds, in: repository)
        screen.form.toggle(try library.folder("folder-keep"))
        #expect(await screen.form.move() == false)
        #expect(screen.form.isUncertain)
        screen.form.toggle(try library.folder("folder-blog"))
        screen.form.toggle(try library.folder("folder-keep"))
        #expect(screen.form.destination?.id == "folder-keep")
        #expect(screen.form.errorMessage?.contains("이미 옮겨졌을 수 있어") == true)

        #expect(await screen.form.move())
        #expect(screen.editor.batchChanges.map(\.count) == [3])
        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        #expect(try await base.allPhotos() == before)
    }

    @Test("새 폴더는 만들었는데 옮기지 못했을 때, 사진은 그대로고 다시 누르면 폴더를 또 만들지 않고 그 폴더로 옮겨야 한다")
    func createdFolderSurvivesFailedMove() async throws {
        let before = try await base.allPhotos()
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .fail : .normal })
        let screen = await open(["photo-01", "photo-02"], in: repository)
        screen.form.toggle(try library.folder("folder-travel"))
        #expect(screen.form.creationHint == "여행 폴더 안에 만들어져요")
        screen.form.newFolder.name = " 2026.12 부산 "
        #expect(await screen.form.newFolder.save(with: screen.form.createFolder))
        let created = try #require(screen.form.destination)
        #expect(created.name == "2026.12 부산" && created.parentId == "folder-travel")
        #expect(screen.form.rows.first { $0.id == created.id } == .init(folder: created, depth: 1, photoCount: 0, isExpanded: nil))
        #expect(try await base.allPhotos() == before, "만들기만으로 사진이 옮겨지지 않는다")

        #expect(await screen.form.move() == false)
        #expect(try await base.allPhotos() == before)
        #expect(await screen.form.move())
        #expect(try await base.folders().filter { $0.name == "2026.12 부산" }.count == 1)
        #expect(Set(try await base.photos(in: created.id).map(\.id)) == ["photo-01", "photo-02"])
        // 되돌려도 만든 폴더는 남는다.
        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        #expect(try await base.allPhotos() == before)
        #expect(try await base.folders().contains { $0.id == created.id })
    }

    @Test("같은 위치에 같은 이름이 있거나 받은 편지함을 골랐을 때, 만들지 않고 고른 폴더는 그대로여야 한다")
    func blocksTakenNames() async throws {
        let screen = await open(["photo-55"], from: "folder-keep")
        screen.form.toggle(try library.folder("folder-jeju"))
        screen.form.newFolder.name = "1일차 "
        #expect(await screen.form.newFolder.save(with: screen.form.createFolder) == false)
        #expect(screen.form.newFolder.errorMessage == "이미 있는 폴더예요")
        #expect(screen.form.destination?.id == "folder-jeju" && screen.form.canPick)

        screen.form.toggle(try library.folder("folder-inbox"))
        #expect(!screen.form.canCreateFolder && screen.form.creationHint == "받은 편지함 안에는 폴더를 만들 수 없어요")

        // 고른 폴더를 다시 누르면 맨 위에 만든다.
        screen.form.toggle(try library.folder("folder-inbox"))
        #expect(screen.form.destination == nil)
        screen.form.newFolder.name = "1일차"
        #expect(await screen.form.newFolder.save(with: screen.form.createFolder))
        #expect(screen.form.destination?.parentId == nil)
    }

    @Test("폴더 나무를 펼치고 접었을 때, 하위 폴더와 하위까지 합친 장 수가 나오고 추천 폴더는 처음부터 펼쳐져 있어야 한다")
    func treeRows() async throws {
        let screen = await open(["photo-01"])
        #expect(screen.form.rows.map(\.folder.name) == ["아카이브", "블로그 대기", "여행", "간직"], "모두 받은 편지함에 있으면 뺀다")
        #expect(screen.form.rows.map(\.photoCount) == [8, 9, 27, 6])
        screen.form.toggleExpansion(of: try library.folder("folder-travel"))
        screen.form.toggleExpansion(of: try library.folder("folder-jeju"))
        #expect(screen.form.rows.map(\.depth) == [0, 0, 0, 1, 2, 2, 0])
        #expect(screen.form.rows.map(\.photoCount) == [8, 9, 27, 27, 12, 11, 6])
        screen.form.toggleExpansion(of: try library.folder("folder-travel"))
        #expect(screen.form.rows.count == 4)
        #expect(!screen.form.showsMoveBar && screen.form.recommendation == nil)

        let mixed = await open(["photo-01", "photo-55"])
        #expect(mixed.form.rows.first?.folder.id == "folder-inbox")

        let trip = try library.inboxPhoto("trip", day: "2026-10-02", place: "애월")
        let recommended = MoveForm(photos: [trip], model: screen.model, editor: screen.editor)
        #expect(recommended.recommendedPath == "여행 / 2026.10 제주")
        #expect(recommended.rows.map(\.folder.name) == ["아카이브", "블로그 대기", "여행", "2026.10 제주", "1일차", "2일차", "간직"])
        #expect(recommended.destination?.id == "folder-jeju" && !recommended.showsMoveBar)
    }
}
