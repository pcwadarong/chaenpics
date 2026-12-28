import Foundation
import Testing
import UIKit
@testable import Chaenpics

private let stackIds: Set<Photo.ID> = ["photo-45", "photo-46", "photo-47", "photo-48", "photo-49"]

/// 폴더에서 골라 태그, 날짜, 시간을 바꾸는 시트까지 이어진 값. 화면은 그리지 않는다.
@MainActor
struct BatchTagDateTests {
    private let library: MockLibrary
    private let base: MockPhotoRepository
    /// 묶음 다섯 장과 다른 폴더의 필름 사진 두 장. 52는 묶음과 같은 날, 40은 전날이다.
    private let pickedIds = stackIds.union(["photo-40", "photo-52"])

    init() throws {
        library = try .load()
        base = MockPhotoRepository(library: library)
    }

    private func picked(_ ids: Set<Photo.ID>, from photos: [Photo]? = nil) -> [Photo] {
        (photos ?? library.photos).filter { ids.contains($0.id) }
    }

    private func tag(_ id: Chaenpics.Tag.ID) throws -> Chaenpics.Tag { try #require(library.tags.first { $0.id == id }) }

    private func tagIds(of photos: [Photo], in photoTags: [PhotoTag]) -> [Photo.ID: Set<Chaenpics.Tag.ID>] {
        Dictionary(uniqueKeysWithValues: photos.map { photo in
            (photo.id, Set(photoTags.filter { $0.photoId == photo.id }.map(\.tagId)))
        })
    }

    private func tagForm(_ ids: Set<Photo.ID>, editor: PhotoEditor) -> BatchTagForm {
        let photos = picked(ids)
        return BatchTagForm(
            photos: photos, tags: library.tags.inChipOrder, tagIds: tagIds(of: photos, in: library.photoTags), editor: editor
        )
    }

    private func detail(_ folderId: Folder.ID, editor: PhotoEditor) async -> Loader<FolderDetail> {
        let model = FolderDetailModel(folderId: folderId, repository: base, editor: editor)
        await model.loader.load()
        return model.loader
    }

    @Test("태그를 누를 때마다, 일부에만 붙은 태그는 모두 붙이기, 모두 떼기, 그대로의 순서로 바뀌고 장 수는 실제로 바뀌는 사진만 세야 한다")
    func togglesTags() throws {
        // 바다는 묶음 다섯 장에만, 콩이는 묶음과 40에 있다.
        let form = tagForm(pickedIds, editor: PhotoEditor(repository: base))
        let sea = try tag("tag-sea"), food = try tag("tag-food")
        #expect(form.title == "7장 태그" && form.picker.batch == nil)
        #expect(form.coverage(of: sea) == .some(5) && form.coverage(of: food) == .none)

        form.toggle(sea)
        #expect(form.coverage(of: sea) == .all)
        #expect(form.picker.batch?.target.changingIds == ["photo-40", "photo-52"])
        #expect(form.picker.batch?.target.detail == "고른 사진 7장 중 2장의 태그를 바꿔요. 5장은 이미 그대로예요\n붙이기: 바다")
        #expect(form.picker.batch?.target.confirmTitle == "2장 태그 바꾸기")
        form.toggle(food)
        #expect(form.picker.batch?.target.detail == "고른 사진 7장의 태그를 바꿔요.\n붙이기: 바다, 음식")
        form.toggle(sea)
        #expect(form.coverage(of: sea) == .none)
        #expect(form.picker.batch?.target.detail == "고른 사진 7장의 태그를 바꿔요.\n붙이기: 음식\n떼기: 바다")
        form.toggle(sea)
        form.toggle(food)
        #expect(form.coverage(of: sea) == .some(5) && form.picker.batch == nil)

        let stack = tagForm(stackIds, editor: PhotoEditor(repository: base))
        stack.toggle(sea)
        #expect(stack.coverage(of: sea) == .none)
        stack.toggle(sea)
        #expect(stack.coverage(of: sea) == .all && stack.picker.batch == nil)
    }

    @Test("묶음이 섞인 사진에 태그를 붙이고 뗐다가 되돌렸을 때, 확인한 장 수만큼만 바뀌고 모두 전 값이며 떠 있던 화면도 같아야 한다")
    func changesAndRestoresTags() async throws {
        let editor = PhotoEditor(repository: base)
        let dayTwo = await detail("folder-jeju-day2", editor: editor)
        let info = PhotoLibrary.loader(repository: base, editor: editor)
        await info.load()
        let cells = try #require(dayTwo.value).grid(filter: .init(), expandedStackIds: []).cells
        var selection = PhotoSelection()
        for id in ["photo-46", "photo-52", "photo-50"] { selection.toggle(try #require(cells.first { $0.id == id })) }
        let photos = selection.selected(in: cells).photos
        let form = BatchTagForm(
            photos: photos, tags: try #require(dayTwo.value).allTags,
            tagIds: try #require(dayTwo.value).tagIds(of: photos), editor: editor
        )
        let before = Set(try await base.photoTags())
        let photosBefore = try await base.allPhotos()

        // 음식은 50에 이미 있고, 콩이는 묶음에만 있다. 거리는 52에만 있어 바꾸지 않는다.
        form.toggle(try tag("tag-food"))
        form.toggle(try tag("tag-kongi"))
        form.toggle(try tag("tag-kongi"))
        #expect(form.picker.batch?.target.confirmTitle == "6장 태그 바꾸기")
        #expect(await form.picker.startSaving()?.value == true)

        let added = stackIds.union(["photo-52"]).map { PhotoTag(photoId: $0, tagId: "tag-food") }
        let removed = stackIds.map { PhotoTag(photoId: $0, tagId: "tag-kongi") }
        let after = try await base.photoTags()
        #expect(Set(after) == before.union(added).subtracting(removed) && after.count == Set(after).count)
        #expect(try await base.allPhotos() == photosBefore)
        func expectScreens(_ photoTags: Set<PhotoTag>) {
            dayTwo.applySavedEdits()
            info.applySavedEdits()
            for photo in photosBefore {
                let expected = Set(photoTags.filter { $0.photoId == photo.id }.map(\.tagId))
                #expect(info.value.map { Set($0.info(of: photo.id)?.tags.map(\.id) ?? []) } == expected, "\(photo.id)")
                #expect(dayTwo.value?.tagIds(of: [photo])[photo.id] == expected, "\(photo.id)")
            }
        }
        expectScreens(Set(after))

        let change = try #require(editor.batchChanges.last)
        #expect(change.count == 6 && change.summary == "사진 6장의 태그를 바꿨어요" && change.fileNames["photo-50"] == nil)
        try await editor.undo(change)
        #expect(Set(try await base.photoTags()) == before)
        expectScreens(before)
        #expect(editor.batchChanges.isEmpty)
    }

    @Test("날짜가 다른 사진을 같은 날로 모았다가 되돌렸을 때, 고른 사진만 시각을 지킨 채 바뀌고 모두 전 값으로 돌아와야 한다")
    func movesAndRestoresDay() async throws {
        // 57은 다른 나라에서 찍었고, 39는 현지 자정 직전, 44는 자정 직후라 UTC로는 같은 날이다.
        let ids = pickedIds.union(["photo-39", "photo-44", "photo-57"])
        let editor = PhotoEditor(repository: base)
        let dayOne = await detail("folder-jeju-day1", editor: editor)
        let info = PhotoLibrary.loader(repository: base, editor: editor)
        await info.load()
        let before = try await base.allPhotos()
        let form = BatchDateForm(photos: picked(ids), editor: editor)
        #expect(form.title == "10장 날짜 바꾸기")
        form.day = try gmtDay("2026-10-03")
        // 묶음 다섯 장과 44, 52는 이미 그날이다.
        #expect(form.picker.batch?.target.detail
            == "고른 사진 10장 중 3장을 2026.10.03으로 바꿔요. 시각은 사진마다 그대로예요. 7장은 이미 그 날짜예요")
        #expect(form.mergedDaysNotice == "지금은 2026.05.14부터 2026.10.03까지 나뉘어 있어요. 하루로 모으면 찍은 순서가 달라질 수 있어요")
        #expect(await form.picker.startSaving()?.value == true)

        let changed: Set<Photo.ID> = ["photo-39", "photo-40", "photo-57"]
        dayOne.applySavedEdits()
        info.applySavedEdits()
        for (old, new) in zip(before, try await base.allPhotos()) {
            #expect(info.value?.info(of: old.id)?.photo == new)
            guard changed.contains(old.id) else {
                #expect(new == old)
                continue
            }
            #expect(new.localDay(of: new.takenAt) == "2026-10-03" && new.takenAtOriginal == old.takenAtOriginal)
            #expect(new.localClock.gmtClock == old.localClock.gmtClock)
        }
        // 1일차는 여행 폴더라 날짜 머리글 없이 잇는다. 날짜는 사진마다 본다.
        #expect(Set(dayOne.value?.items.map(\.day) ?? []) == ["2026-10-03", "2026-10-02"])

        let change = try #require(editor.batchChanges.last)
        #expect(change.count == 3 && change.summary == "사진 3장을 2026.10.03으로 바꿨어요")
        // 사진 정보에서 보이는 되돌리기와 같은 기록이라, 한쪽에서 되돌리면 둘 다 없어진다.
        let inInfo = try #require(editor.lastDateChange(of: "photo-40"))
        #expect(inInfo.id == change.id && inInfo.photoIds == changed && editor.lastDateChange(of: "photo-52") == nil)
        #expect(inInfo.undoTitle == "날짜 되돌리기")
        try await editor.undo(inInfo)
        #expect(try await base.allPhotos() == before)
        #expect(editor.batchChanges.isEmpty && editor.dateChanges.isEmpty)
        dayOne.applySavedEdits()
        #expect(Set(dayOne.value?.items.map(\.day) ?? []) == ["2026-10-02"])
    }

    @Test("고른 사진의 시간을 밀었다가 되돌렸을 때, 고른 사진만 똑같이 밀리고 모두 전 값으로 돌아와야 한다", arguments: [540, -570])
    func shiftsAndRestores(minutes: Int) async throws {
        let editor = PhotoEditor(repository: base)
        let before = try await base.allPhotos()
        let form = BatchDateForm(photos: picked(pickedIds), editor: editor)
        form.showShift()
        #expect(form.title == "7장 시간 밀기" && form.picker.batch == nil)
        form.amount = TimeShiftAmount(isLater: minutes > 0, hours: abs(minutes) / 60, minutes: abs(minutes) % 60)
        #expect(form.sampleTimes?.current == "2026.10.02 15:00")
        #expect(form.sampleTimes?.shifted == (minutes > 0 ? "2026.10.03 00:00" : "2026.10.02 05:30"))
        #expect(form.picker.batch?.target.confirmTitle == "7장 시간 밀기")
        #expect(await form.picker.startSaving()?.value == true)
        for (old, new) in zip(before, try await base.allPhotos()) {
            var expected = old
            if pickedIds.contains(old.id) { expected.takenAtOverride = old.takenAt.shifted(byMinutes: minutes) }
            #expect(new == expected)
        }
        let change = try #require(editor.batchChanges.last)
        #expect(change.count == 7 && editor.lastDateChange(of: "photo-46")?.action == .shift(minutes: minutes))
        try await editor.undo(change)
        #expect(try await base.allPhotos() == before)
        #expect(editor.batchChanges.isEmpty && editor.dateChanges.isEmpty)
    }

    @Test("시간 밀기에서 날짜로 돌아왔을 때, 고른 날짜로 다시 저장할 수 있고 다시 넘어가면 밀 시간이 남아 있으며 저장하기 전에는 사진이 그대로여야 한다")
    func returnsFromShiftToDay() async throws {
        let before = try await snapshot()
        let form = BatchDateForm(photos: picked(pickedIds), editor: PhotoEditor(repository: base))
        let day = try gmtDay("2026-10-03")
        form.day = day
        let dayDetail = try #require(form.picker.batch?.target.detail)
        form.showShift()
        form.amount = TimeShiftAmount(isLater: true, hours: 2, minutes: 0)
        form.showDay()
        #expect(form.title == "7장 날짜 바꾸기" && form.day == day)
        #expect(form.picker.batch?.target.detail == dayDetail)
        form.showShift()
        #expect(form.amount.total == 120 && form.picker.batch?.target.confirmTitle == "7장 시간 밀기")
        #expect(try await snapshot() == before)
    }

    enum Kind: CaseIterable { case tags, day, shift }

    private func pick(_ kind: Kind, _ ids: Set<Photo.ID>, editor: PhotoEditor) throws -> BatchPicker {
        if kind == .tags {
            let form = tagForm(ids, editor: editor)
            form.toggle(try tag("tag-best"))
            return form.picker
        }
        let form = BatchDateForm(photos: picked(ids), editor: editor)
        if kind == .day {
            form.day = try gmtDay("2026-10-09")
        } else {
            form.showShift()
            form.amount.hours = 9
        }
        return form.picker
    }

    private func snapshot() async throws -> [AnyHashable] {
        [AnyHashable(try await base.allPhotos()), AnyHashable(Set(try await base.photoTags()))]
    }

    @Test("저장됐는데 응답만 받지 못했을 때, 다른 값을 고를 수 없고 다시 눌러도 한 번만 바뀌며 모두 전 값으로 되돌려야 한다", arguments: Kind.allCases)
    func lostResponseIsReplayed(kind: Kind) async throws {
        let repository = ScriptedRepository(
            base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal }, undoStep: { $0 == 1 ? .succeedThenFail : .normal }
        )
        let editor = PhotoEditor(repository: repository)
        let before = try await snapshot()
        let picker = try pick(kind, pickedIds, editor: editor)
        let action = picker.batch?.target.action

        #expect(await picker.startSaving()?.value == false)
        #expect(picker.isUncertain && !picker.canPick)
        picker.pick(.shift(minutes: 1))
        #expect(picker.batch?.target.action == action)
        let saved = try await snapshot()
        #expect(saved != before)
        #expect(await picker.startSaving()?.value == true)
        #expect(try await snapshot() == saved)
        #expect(editor.batchChanges.map(\.count) == [7])

        // 되돌리기의 응답을 받지 못해도 한 번만 되돌린다.
        let info = PhotoLibrary.loader(repository: base, editor: editor)
        await info.load()
        let change = try #require(editor.batchChanges.last)
        await #expect(throws: URLError.self) { try await editor.undo(change) }
        try await editor.undo(change)
        #expect(try await snapshot() == before && editor.batchChanges.isEmpty)
        info.applySavedEdits()
        for photo in picked(pickedIds) {
            #expect(info.value?.info(of: photo.id)?.photo == photo)
            #expect(info.value?.info(of: photo.id)?.tags.contains { $0.id == "tag-best" } == false)
        }
    }

    @Test("시간을 민 응답을 잃고 예전 시각이 보이는 채로 다시 열어 같은 만큼 밀었을 때, 이미 저장됐다고 알리고 고른 시간을 비워 두 번 밀리지 않아야 한다")
    func reopenedShiftIsNotDoubled() async throws {
        let editor = PhotoEditor(repository: ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal }))
        #expect(await (try pick(.shift, pickedIds, editor: editor)).startSaving()?.value == false)
        let saved = try await snapshot()

        // 처음 시트를 닫고, 폴더를 다시 읽지 못해 예전 시각을 든 채로 다시 연다.
        let form = BatchDateForm(photos: picked(pickedIds), editor: editor)
        form.showShift()
        form.amount.hours = 9
        #expect(await form.picker.startSaving()?.value == false)
        #expect(form.picker.clearedMessage == "앞에서 누른 +9시간이 이미 저장되어 있어 더 밀지 않았어요")
        #expect(form.amount.total == 0 && form.picker.batch == nil)

        form.picker.batch?.confirmAgain()
        #expect(await form.picker.startSaving()?.value != true)
        #expect(try await snapshot() == saved)

        // 미리보기와 다음 밀기는 이미 밀린 시각에서 시작한다.
        form.amount.minutes = 1
        #expect(form.picker.clearedMessage == nil)
        #expect(await form.picker.startSaving()?.value == true)
        try await editor.undo(try #require(editor.batchChanges.last))
        #expect(try await snapshot() == saved)
    }

    /// 시간은 달라진 사진을 보고 다시 골라야 하고, 나머지는 다시 확인하면 된다.
    private func confirmAgain(_ picker: BatchPicker, _ kind: Kind) {
        if kind == .shift { picker.pick(.shift(minutes: 540)) } else { picker.batch?.confirmAgain() }
    }

    @Test("확인하는 사이에 고른 사진이 휴지통으로 가거나 값이 달라졌을 때, 아무것도 바꾸지 않고 새 장 수를 다시 확인받아야 한다", arguments: Kind.allCases)
    func changedTargetNeedsNewConfirmation(kind: Kind) async throws {
        let editor = PhotoEditor(repository: base)
        let picker = try pick(kind, pickedIds, editor: editor)
        _ = try await base.trashPhotos(["photo-45"], confirmedCount: nil, changeId: "other")
        var before = try await snapshot()
        #expect(await picker.startSaving()?.value == false)
        #expect((picker.clearedMessage ?? picker.batch?.errorMessage) == "고른 사진이 7장에서 6장으로 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요")
        #expect(picker.photos.count == 6 && picker.startSaving() == nil)
        #expect(try await snapshot() == before)
        confirmAgain(picker, kind)

        // 이번에는 장 수는 같고 바꾸려던 값만 달라진다.
        if kind == .tags {
            _ = try await base.editTags(["tag-best": true], of: ["photo-46"], confirmedCount: nil)
        } else {
            let photo = try await base.photo(id: "photo-46")
            let edits = PhotoEdits(takenAtOverride: photo.takenAtShifted(byMinutes: 5))
            _ = try await base.editPhotos(["photo-46": edits], confirmedCount: nil)
        }
        before = try await snapshot()
        #expect(await picker.startSaving()?.value == false)
        #expect((picker.clearedMessage ?? picker.batch?.errorMessage)?.contains("달라져서 아무것도 바꾸지 않았어요") == true)
        #expect(try await snapshot() == before && editor.batchChanges.isEmpty)
        confirmAgain(picker, kind)
        #expect(await picker.startSaving()?.value == true)
        let change = try #require(editor.batchChanges.last)
        #expect(change.count == (kind == .tags ? 5 : 6))
        try await editor.undo(change)
        #expect(try await snapshot() == before)
    }

    @Test("바꾼 뒤 한 장이 또 바뀌었을 때, 하나도 되돌리지 않고 그 사진의 이름을 알려야 한다", arguments: Kind.allCases)
    func laterChangeStopsUndo(kind: Kind) async throws {
        let editor = PhotoEditor(repository: base)
        #expect(await (try pick(kind, pickedIds, editor: editor)).startSaving()?.value == true)
        if kind == .tags {
            _ = try await base.editTags(["tag-best": false], of: ["photo-47"], confirmedCount: nil)
        } else {
            try await editor.save(PhotoEdits(takenAtOverride: .clear), for: "photo-47")
        }
        let before = try await snapshot()
        let change = try #require(editor.batchChanges.last)
        let undo = UndoForm(laterChange: change.laterChange)
        #expect(await undo.undo(with: { try await editor.undo(change) }, fileName: { change.fileNames[$0] }) == false)
        let fileName = try #require(library.photos.first { $0.id == "photo-47" }).fileName
        let reason = kind == .tags ? "같은 태그를 또 바꾼" : "날짜나 시간을 또 바꾼"
        #expect(undo.errorMessage == "그 뒤에 \(reason) 사진이 1장 있어 하나도 되돌리지 않았어요\n\(fileName)")
        #expect(try await snapshot() == before && editor.batchChanges == [change])
    }

    @Test("롤 날짜를 바꾼 뒤 그 롤의 일부를 골라 또 바꿨을 때, 사진 정보에는 나중 것부터 나오고 처음 값까지 돌아와야 한다")
    func undoesAfterRollChange() async throws {
        let editor = PhotoEditor(repository: base)
        let before = try await base.allPhotos()
        let roll = try #require(FilmRoll.grouped(library.photos).first { $0.photoIds == rollIds })
        try await editor.moveRoll(of: "photo-40", to: try gmtDay("2026-10-05"), confirmed: roll)
        let form = BatchDateForm(photos: picked(["photo-40", "photo-46"], from: try await base.allPhotos()), editor: editor)
        form.day = try gmtDay("2026-10-09")
        #expect(await form.picker.startSaving()?.value == true)
        for rollNo in [nil, "07"] {
            let change = try #require(editor.lastDateChange(of: "photo-40"))
            #expect(change.rollNo == rollNo)
            try await editor.undo(change)
        }
        #expect(try await base.allPhotos() == before)
    }

    @Test("여러 장의 태그와 날짜를 바꾼 뒤 사진을 옮긴 날의 메모를 지웠을 때, 어느 쪽을 먼저 되돌려도 서로 건드리지 않고 모두 돌아와야 한다", arguments: [true, false])
    func undoesWithDayMemo(memoFirst: Bool) async throws {
        let editor = PhotoEditor(repository: base)
        let owner = AttachmentOwner.day("2026-10-09")
        let memo = try #require(try await editor.saveMemo(.add(owner, "그날"), of: owner, changeId: "add").first)
        let before = try await snapshot()
        let memos = Set(try await base.memos())
        let days = Loader(editor: editor) { [base] in try await PhotoDays(photos: base.allPhotos(), memos: base.memos()) }
        await days.load()

        for kind in [Kind.tags, .day] {
            #expect(await (try pick(kind, pickedIds, editor: editor)).startSaving()?.value == true)
        }
        _ = try await editor.saveMemo(.remove(memo.id), of: owner, changeId: "remove")
        let changed = try await snapshot()
        days.applySavedEdits()
        var day = try #require(days.value).day(try gmtDay("2026-10-09"))
        #expect(pickedIds.isSubset(of: day.photos.map(\.id)) && day.memos.isEmpty)

        func undoMemo() async throws {
            await editor.undo(try #require(editor.lastRemoved(.memo, of: owner)))
            #expect(Set(try await base.memos()) == memos)
        }
        if memoFirst {
            try await undoMemo()
            #expect(try await snapshot() == changed && editor.batchChanges.count == 2)
        }
        while let change = editor.batchChanges.last { try await editor.undo(change) }
        #expect(try await snapshot() == before)
        if !memoFirst { try await undoMemo() }

        #expect(try await snapshot() == before)
        #expect(editor.dateChanges.isEmpty && editor.removedAttachments.isEmpty)
        days.applySavedEdits()
        day = try #require(days.value).day(try gmtDay("2026-10-09"))
        #expect(pickedIds.isDisjoint(with: day.photos.map(\.id)) && day.memos == [memo])
    }

    @Test("사진 화면에서 저장하지 못한 태그가 남은 사진을 골라 같은 태그를 바꿨을 때, 예전에 고른 값을 다시 저장하지 않아야 한다")
    func batchReplacesFailedTags() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)
        editor.setTag("tag-best", isOn: false, for: "photo-40")
        editor.setTag("tag-sky", isOn: true, for: "photo-40")
        try await waitUntil { editor.failedTagPhotoIds == ["photo-40"] }
        #expect(await (try pick(.tags, ["photo-40", "photo-46"], editor: editor)).startSaving()?.value == true)
        #expect(editor.unsavedTags == ["photo-40": ["tag-sky": true]])
        editor.retryTags()
        try await waitUntil { editor.unsavedTags.isEmpty }
        let tags = Set(try await base.photoTags())
        #expect(tags.isSuperset(of: ["tag-best", "tag-sky"].map { PhotoTag(photoId: "photo-40", tagId: $0) }))
    }

    @Test("사진 화면에서 누른 태그가 아직 저장되는 중일 때, 그 저장이 끝난 값으로 맞춰 본 뒤에 바꿔야 한다", .timeLimit(.minutes(1)))
    func waitsForSavingTags() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .wait : .normal })
        let editor = PhotoEditor(repository: repository)
        editor.setTag("tag-best", isOn: true, for: "photo-40")
        await repository.editGate.waitForCalls(1)
        let picker = try pick(.tags, ["photo-40", "photo-46"], editor: editor)
        let saving = try #require(picker.startSaving())
        #expect(!picker.canPick && picker.startSaving() == nil)
        await repository.editGate.open(1)
        #expect(await saving.value == false)
        #expect(picker.batch?.target.changingIds == ["photo-46"])
        #expect(await repository.editCalls.count == 1)
    }

    @Test("태그를 한 번에 보낼 수 있는 수만큼 골랐을 때, 더 고를 수 없지만 고른 것은 뺄 수 있어야 한다")
    func limitsTags() throws {
        let tags = (0...maxTagsPerEdit).map { Chaenpics.Tag(id: "t\($0)", kind: .topic, name: "\($0)", status: .fixed) }
        let form = BatchTagForm(photos: picked(["photo-01"]), tags: tags, tagIds: [:], editor: PhotoEditor(repository: base))
        for tag in tags { form.toggle(tag) }
        #expect(form.isFull && form.coverage(of: tags[maxTagsPerEdit]) == .none)
        #expect(form.picker.batch?.target.tagChoices.count == maxTagsPerEdit)
        form.toggle(tags[0])
        form.toggle(tags[maxTagsPerEdit])
        #expect(form.coverage(of: tags[0]) == .none && form.coverage(of: tags[maxTagsPerEdit]) == .all)
    }

    @Test("고르는 동안 날짜가 바뀌어 순서와 머리글이 달라졌을 때, 고른 사진은 그대로고 다른 사진이 들어오지 않아야 한다")
    func selectionSurvivesReorder() async throws {
        let editor = PhotoEditor(repository: base)
        let dayTwo = await detail("folder-jeju-day2", editor: editor)
        let cells = { dayTwo.value?.grid(filter: .init(), expandedStackIds: []).cells ?? [] }
        var selection = PhotoSelection()
        for id in ["photo-46", "photo-52"] { selection.toggle(try #require(cells().first { $0.id == id })) }
        let orderBefore = cells().map(\.id)
        // 고른 한 장과 고르지 않은 한 장의 날짜가 바뀐다.
        for id in ["photo-52", "photo-51"] {
            let photo = try await base.photo(id: id)
            try await editor.save(PhotoEdits(takenAtOverride: photo.takenAtMoved(to: try gmtDay("2026-10-01"))), for: id)
        }
        dayTwo.applySavedEdits()
        #expect(cells().map(\.id) != orderBefore)
        selection.limit(to: cells())
        #expect(Set(selection.selected(in: cells()).photos.map(\.id)) == stackIds.union(["photo-52"]))
    }

    @Test("고른 사진이 모두 시트가 처음 보여 주는 날일 때, 고르기 전에는 막대가 없고 다른 날을 골라야 나와야 한다")
    func sameDayShowsNoBarUntilPicked() throws {
        // 52는 묶음과 같은 날이다.
        let form = BatchDateForm(photos: picked(stackIds.union(["photo-52"])), editor: PhotoEditor(repository: base))
        let day = form.day
        #expect(form.picker.batch == nil)

        form.day = day.addingTimeInterval(24 * 60 * 60)
        #expect(form.picker.batch?.target.confirmTitle == "6장 날짜 바꾸기")
        form.day = day
        #expect(form.picker.batch == nil)
        // 날짜가 다른 사진이 섞여 있으면 처음부터 바뀌는 사진이 있다.
        #expect(BatchDateForm(photos: picked(pickedIds), editor: PhotoEditor(repository: base)).picker.batch != nil)
    }

    @Test("여러 장 태그 시트에서 만든 이름이 서버에 이미 있을 때, 그 태그가 목록에 들어오고 붙일 것으로 골라져야 한다")
    func picksTagTheServerAlreadyHas() async throws {
        let editor = PhotoEditor(repository: base)
        let form = tagForm(pickedIds, editor: editor)
        // 앞의 시도가 서버에 만들고 응답만 잃은 경우다. 시트가 연 목록에는 없다.
        let lost = try await base.createTag(name: "응답 잃은 태그", kind: .topic)
        #expect(!form.tags.contains(lost))
        let newTag = NewTagForm()
        newTag.name = "응답 잃은 태그"

        let saved = try #require(await newTag.save(with: editor.createTag))
        form.pickOn(saved)
        #expect(saved == lost && newTag.errorMessage == nil)
        #expect(form.tags.contains(lost) && form.coverage(of: lost) == .all)
        #expect(form.picker.batch?.target.confirmTitle == "7장 태그 바꾸기")
    }

    @Test("여러 장 태그 시트에서 새 태그를 만들었을 때, 목록에 들어오고 고른 사진 모두에 붙일 것으로 골라져야 한다")
    func picksCreatedTag() async throws {
        let form = tagForm(pickedIds, editor: PhotoEditor(repository: base))
        let created = try await base.createTag(name: "새 태그 시험", kind: .topic)

        form.pickOn(created)
        #expect(form.tags.contains(created) && form.coverage(of: created) == .all)
        #expect(form.picker.batch?.target.confirmTitle == "7장 태그 바꾸기")
        // 이미 고른 태그를 다시 넘겨도 떼지 않는다.
        form.pickOn(created)
        #expect(form.coverage(of: created) == .all)
    }
}

/// 선택 바에서 시트를 열어 저장하기까지 화면이 이어지는지.
@MainActor
struct BatchTagDateScreenTests {
    private static let stack = "묶음 5장, 사진, 2026.10.03 · 서귀포, 즐겨찾기"

    @Test("묶음과 사진을 골라 태그를 붙였을 때, 일부에만 붙은 태그가 그렇게 보이고 저장하면 고르기가 끝나야 한다", .timeLimit(.minutes(1)))
    func tagsFromSelectionBar() async throws {
        let library = try MockLibrary.load()
        let base = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: base)
        let screen = try HostedScreen(FolderScreen(
            folder: try #require(library.folders.first { $0.id == "folder-jeju-day2" }), parents: [], repository: base,
            editor: editor, open: { _ in }
        ), pushed: true)
        try await screen.find(Self.stack)
        try await screen.tap("선택")
        try await screen.find("선택 취소")
        try await screen.tap(Self.stack)
        // 필름 사진에는 콩이가 없다.
        let film = try #require(screen.elements.compactMap(\.accessibilityLabel).last { $0.hasPrefix("필름 사진") })
        try await screen.tap(film)
        try await screen.tap("고른 사진 태그")
        try await screen.find("6장 태그")
        try await screen.tap("콩이, 6장 중 5장")
        // 시트 뒤의 폴더에도 같은 이름의 거르기 칩이 있다.
        try await waitUntil { screen.elements.contains { $0.accessibilityLabel == "콩이" && $0.isSelected } }
        try await screen.tap("1장 태그 바꾸기")
        try await screen.find("선택")
        #expect(editor.batchChanges.map(\.count) == [1])
    }
}
