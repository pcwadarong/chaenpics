import Foundation
import Testing
import UIKit
@testable import Chaenpics

/// 바꾼 날짜가 없는 사진(41), 현지 자정 직전(42), 다른 시간대(43)가 섞인 롤이 든 목데이터.
private func mixedLibrary() throws -> MockLibrary {
    var library = try MockLibrary.load()
    library.photos = try library.photos.map { photo in
        switch photo.id {
        case "photo-41": try photo.changing(id: photo.id, ["takenAtOverride": nil])
        case "photo-42":
            try photo.changing(id: photo.id, [
                "takenAtOverride": Date("2026-10-02T14:50:00Z", strategy: .iso8601).timeIntervalSinceReferenceDate,
            ])
        case "photo-43": try photo.changing(id: photo.id, ["tzOffset": -600])
        default: photo
        }
    }
    return library
}

private func rollTarget(_ photos: [Photo]) throws -> TimeShiftTarget {
    let roll = try #require(FilmRoll.grouped(photos).first { $0.photoIds == rollIds })
    return TimeShiftTarget(photo: try #require(photos.first { $0.id == "photo-42" }), roll: roll)
}

@MainActor
struct TimeShiftEditTests {
    private let library: MockLibrary
    private let base: MockPhotoRepository
    private let target: TimeShiftTarget

    init() throws {
        library = try mixedLibrary()
        base = MockPhotoRepository(library: library)
        target = try rollTarget(library.photos)
    }

    @Test(
        "자정, 시간대, 바꾼 날짜가 섞인 롤을 밀었다가 되돌렸을 때, 롤의 사진만 모두 똑같이 밀리고 바꾸기 전 값으로 돌아와야 한다",
        arguments: [540, -570, 1, 48 * 60]
    )
    func shiftsAndRestoresWholeRoll(minutes: Int) async throws {
        let editor = PhotoEditor(repository: base)
        let loader = PhotoLibrary.loader(repository: base, editor: editor)
        await loader.load()
        let before = try await base.allPhotos()

        try await editor.shiftTime(of: target, byMinutes: minutes)
        loader.applySavedEdits()
        for (old, new) in zip(before, try await base.allPhotos()) {
            var expected = old
            if rollIds.contains(old.id) {
                expected.takenAtOverride = old.takenAt.addingTimeInterval(TimeInterval(minutes * 60))
            }
            // 시차와 파일에 찍힌 시각을 포함해 다른 값은 하나도 바뀌지 않는다.
            #expect(new == expected)
            #expect(loader.value?.info(of: old.id)?.photo == expected)
        }

        let change = try #require(editor.lastDateChange(of: "photo-54"))
        #expect(change.photoIds == rollIds && change.action == .shift(minutes: minutes))
        try await editor.undo(change)
        loader.applySavedEdits()
        #expect(try await base.allPhotos() == before)
        for old in before { #expect(loader.value?.info(of: old.id)?.photo == old) }
        #expect(editor.dateChanges.isEmpty)
    }

    @Test("이미 날짜를 바꾼 롤의 사진 한 장만 밀었을 때, 그 사진만 밀리고 되돌리면 파일 날짜가 아니라 바로 전 값이어야 한다")
    func shiftsOnePhoto() async throws {
        let editor = PhotoEditor(repository: base)
        let before = try await base.allPhotos()
        let photo = target.photo
        let override = try #require(photo.takenAtOverride)

        try await editor.shiftTime(of: TimeShiftTarget(photo: photo, photos: [photo]), byMinutes: 540)
        let after = try await base.allPhotos()
        #expect(zip(before, after).filter { $0 != $1 }.map(\.0.id) == [photo.id])
        #expect(try await base.photo(id: photo.id).takenAtOverride == override.addingTimeInterval(540 * 60))

        #expect(editor.lastDateChange(of: "photo-40") == nil)
        try await editor.undo(try #require(editor.lastDateChange(of: photo.id)))
        #expect(try await base.allPhotos() == before)
    }

    @Test("롤이 아닌 여러 장을 밀었을 때, 고른 사진만 밀려야 한다")
    func shiftsChosenPhotos() async throws {
        let chosen = library.photos.filter { ["photo-01", "photo-04", "photo-40"].contains($0.id) }
        let editor = PhotoEditor(repository: base)
        try await editor.shiftTime(of: TimeShiftTarget(photo: chosen[0], photos: chosen), byMinutes: -90)

        for old in library.photos.filter({ $0.deletedAt == nil }) {
            let moved = try await base.photo(id: old.id).takenAt.timeIntervalSince(old.takenAt)
            #expect(moved == (chosen.contains(old) ? -90 * 60 : 0), "\(old.id)")
        }
        #expect(editor.lastDateChange(of: "photo-40")?.name == "사진 3장")
    }

    @Test("밀어서 파일에 찍힌 시각과 같아졌을 때, 바꾼 값이 남지 않아야 한다")
    func clearsOverrideAtFileTime() async throws {
        let editor = PhotoEditor(repository: base)
        let file = try await base.photo(id: "photo-41")
        #expect(file.takenAtOverride == nil)
        for minutes in [540, -540] {
            let photo = try await base.photo(id: file.id)
            try await editor.shiftTime(of: TimeShiftTarget(photo: photo, photos: [photo]), byMinutes: minutes)
        }
        #expect(try await base.photo(id: file.id) == file)
    }

    @Test("저장된 뒤 응답만 받지 못해 다시 눌렀을 때, 한 번만 밀리고 화면에는 저장된 시각이 나와야 한다", arguments: [true, false])
    func lostResponseShiftsOnce(isRoll: Bool) async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let loader = PhotoLibrary.loader(repository: repository, editor: editor)
        await loader.load()
        let target = isRoll ? target : TimeShiftTarget(photo: target.photo, photos: [target.photo])
        let form = TimeShiftForm(target: target)
        let store = { (minutes: Int, confirmed: TimeShiftTarget) in
            try await editor.shiftTime(of: confirmed, byMinutes: minutes)
        }
        form.amount.hours = 9
        form.confirm()

        #expect(await form.save(with: store) == false)
        #expect(form.errorMessage == "시간을 밀지 못했어요. 다시 시도해 주세요")
        #expect(await form.save(with: store) == false)
        #expect(form.errorMessage == "앞에서 누른 +9시간이 이미 저장되어 있어 더 밀지 않았어요")
        // 이미 밀린 시각에서 또 밀리지 않게 고른 시간을 비운다.
        #expect(form.shift == 0 && !form.canProceed && !form.isConfirming)
        #expect(form.currentText == "2026.10.03 08:50")

        loader.applySavedEdits()
        for old in target.photos {
            let new = try await base.photo(id: old.id)
            #expect(new.takenAt == old.takenAt.addingTimeInterval(540 * 60))
            #expect(loader.value?.info(of: old.id)?.photo == new)
        }
        #expect(await repository.editCalls.count == 1)
    }

    @Test("확인한 뒤에 사진이 휴지통으로 가거나 시각이 달라졌을 때, 아무것도 바꾸지 않고 지금 사진을 알려야 한다")
    func changedPhotosStopShift() async throws {
        var trashed = library
        let index = try #require(trashed.photos.firstIndex { $0.id == "photo-41" })
        trashed.photos[index].deletedAt = .now
        var moved = library
        moved.photos[index].takenAtOverride = .now
        for (library, count) in [(trashed, 6), (moved, 7)] {
            let base = MockPhotoRepository(library: library)
            let before = try await base.allPhotos()
            let editor = PhotoEditor(repository: base)
            for confirmed in [target, TimeShiftTarget(photo: target.photo, photos: target.photos)] {
                let error = await #expect(throws: TimeShiftTargetChangedError.self) {
                    try await editor.shiftTime(of: confirmed, byMinutes: 60)
                }
                #expect(error?.target.photos.count == count && error?.target.rollNo == confirmed.rollNo)
            }
            #expect(try await base.allPhotos() == before)
            #expect(editor.dateChanges.isEmpty)
        }
    }

    @Test("롤 날짜를 바꾼 뒤 시간을 밀었을 때, 마지막 것부터 되돌려 처음 값까지 돌아와야 한다")
    func undoesMixedChangesInReverse() async throws {
        let editor = PhotoEditor(repository: base)
        let before = try await base.allPhotos()
        let roll = FilmRoll(rollNo: "07", photos: target.photos)
        try await editor.moveRoll(of: "photo-40", to: try gmtDay("2026-10-05"), confirmed: roll)
        try await editor.shiftTime(of: try rollTarget(try await base.allPhotos()), byMinutes: 540)

        for action in [DateChange.Action.shift(minutes: 540), .day("2026.10.05")] {
            let change = try #require(editor.lastDateChange(of: "photo-40"))
            #expect(change.action == action)
            try await editor.undo(change)
        }
        #expect(try await base.allPhotos() == before)
    }
}

@MainActor
struct TimeShiftFormTests {
    private let target: TimeShiftTarget

    init() throws {
        target = try rollTarget(try mixedLibrary().photos)
    }

    @Test("시간을 골랐을 때, 찍은 곳의 시계로 지금과 바꾼 뒤를 보여주고 날짜가 넘어가면 날짜도 바뀌어야 한다")
    func previewsLocalTime() throws {
        let form = TimeShiftForm(target: target)
        #expect(form.currentText == "2026.10.02 23:50" && form.shiftedText == form.currentText)
        #expect(!form.canProceed)
        form.amount.minutes = 10
        #expect(form.shift == 10 && form.shiftedText == "2026.10.03 00:00")
        form.amount.isLater = false
        form.amount.hours = 24
        #expect(form.shift == -1_450 && form.shiftedText == "2026.10.01 23:40")
    }

    @Test("한 장이면 바로 저장하고, 여러 장이면 장 수를 확인하지 않은 채로는 저장하지 않아야 한다")
    func confirmsOnlyManyPhotos() async {
        var stored: [Int] = []
        let many = TimeShiftForm(target: target)
        many.amount.hours = 9
        #expect(await many.save { minutes, _ in stored.append(minutes) } == false)
        many.confirm()
        many.pickAgain()
        #expect(await many.save { minutes, _ in stored.append(minutes) } == false)
        #expect(stored.isEmpty && many.shift == 540)

        let one = TimeShiftForm(target: TimeShiftTarget(photo: target.photo, photos: [target.photo]))
        #expect(await one.save { minutes, _ in stored.append(minutes) } == false)
        one.amount.hours = 9
        #expect(await one.save { minutes, _ in stored.append(minutes) })
        #expect(stored == [540])
    }

    @Test("저장하는 중이나 시트가 내려가는 동안 다시 눌렀을 때, 한 번만 저장해야 한다", .timeLimit(.minutes(1)), arguments: [true, false])
    func savesOnce(isRoll: Bool) async {
        let gate = Gate()
        let form = TimeShiftForm(target: isRoll ? target : TimeShiftTarget(photo: target.photo, photos: [target.photo]))
        form.amount.hours = 9
        form.confirm()
        let saving = Task { await form.save { _, _ in _ = await gate.enter() } }
        await gate.waitForCalls(1)
        #expect(await form.save { _, _ in _ = await gate.enter() } == false)
        await gate.open(1)
        #expect(await saving.value)
        #expect(await form.save { _, _ in _ = await gate.enter() } == false)
        #expect(await gate.calls == 1)
    }

    @Test("사진이 달라졌거나 지우는 중일 때, 이유를 알리고 그대로는 다시 저장할 수 없어야 한다")
    func explainsFailures() async throws {
        let form = TimeShiftForm(target: target)
        let latest = TimeShiftTarget(
            photo: target.photo, roll: FilmRoll(rollNo: "07", photos: target.photos.filter { $0.id != "photo-40" })
        )
        form.amount.hours = 9
        form.confirm()
        _ = await form.save { _, _ in throw TimeShiftTargetChangedError(target: latest) }
        #expect(form.errorMessage == "롤의 사진이 7장에서 6장으로 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요")
        #expect(!form.isConfirming && !form.canProceed && form.target == latest)

        form.amount.hours = 9
        form.confirm()
        _ = await form.save { _, _ in throw PhotoRepositoryError.photoPurging(["photo-41"]) }
        #expect(form.errorMessage == "완전히 지우는 중인 사진이 있어 시간을 밀 수 없어요")
        #expect(!form.canPick && !form.canProceed)
    }

    @Test("저장하지 못하고 날짜 시트로 돌아갔을 때, 확인은 내려놓되 안내는 남고, 시간을 다시 고르면 안내가 지워져야 한다")
    func leavesConfirmationWithMessage() async throws {
        let form = TimeShiftForm(target: target)
        form.amount.hours = 9
        form.confirm()
        #expect(await form.save { _, _ in throw APIError.unreachable(.notConnectedToInternet) } == false)
        #expect(form.isConfirming && form.errorMessage == ConfirmedSave.unreachableMessage)
        form.leaveConfirmation()
        #expect(!form.isConfirming && form.errorMessage == ConfirmedSave.unreachableMessage && form.shift == 540)

        let latest = TimeShiftTarget(
            photo: target.photo, roll: FilmRoll(rollNo: "07", photos: target.photos.filter { $0.id != "photo-40" })
        )
        form.confirm()
        _ = await form.save { _, _ in throw TimeShiftTargetChangedError(target: latest) }
        let changed = "롤의 사진이 7장에서 6장으로 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요"
        form.leaveConfirmation()
        #expect(form.errorMessage == changed)

        form.pickAgain()
        #expect(form.errorMessage == nil)
    }

    @Test("무엇을 얼마나 밀었는지에 따라, 대상과 부호가 붙은 시간을 알려야 한다")
    func describesChange() {
        let change = { (rollNo: String?, count: Int, minutes: Int) in
            DateChange(id: "c", rollNo: rollNo, photoIds: Set((0..<count).map(String.init)), action: .shift(minutes: minutes))
        }
        #expect(change("07", 7, 540).summary == "롤 7장의 시각을 +9시간 밀었어요")
        #expect(change(nil, 1, -570).summary == "이 사진의 시각을 −9시간 30분 밀었어요")
        #expect(change(nil, 1, -30).undoDetail == "이 사진을 −30분 밀기 전의 시각으로 되돌려요")
        #expect(change("07", 7, 540).undoDetail == "롤 07의 사진 7장을 모두 +9시간 밀기 전의 시각으로 되돌려요")
    }

    @Test("여러 장의 시간을 고르고 눌렀을 때, 장 수와 바뀔 시각을 보여주고 확인을 눌러야만 저장해야 한다", .timeLimit(.minutes(1)))
    func sheetConfirmsCount() async throws {
        var stored: [(Int, TimeShiftTarget)] = []
        let screen = try HostedScreen(TimeShiftSheet(form: TimeShiftForm(target: target)) { stored.append(($0, $1)) })
        #expect(try await !screen.find("이만큼 밀기").isEnabled)
        try await screen.find("롤 07 · 7장")
        try await waitUntil { screen.window.descendant(UIPickerView.self) != nil }
        let wheel = try #require(screen.window.descendant(UIPickerView.self))
        wheel.selectRow(9, inComponent: 0, animated: false)
        wheel.delegate?.pickerView?(wheel, didSelectRow: 9, inComponent: 0)
        try await screen.find("바꾸면, 2026.10.03 08:50")
        try await screen.tap("이르게")
        try await screen.find("바꾸면, 2026.10.02 14:50")

        let pickerButtonY = try await screen.find("이만큼 밀기").accessibilityFrame.minY
        try await screen.tap("이만큼 밀기")
        try await screen.find("롤 07의 사진 7장을 모두 −9시간 밀어요. 사진 사이의 간격과 순서는 그대로예요")
        try await screen.find("지금, 2026.10.02 23:50")
        #expect(stored.isEmpty)
        // 같은 곳을 두 번 이어 눌러도 확인 버튼에 닿지 않는다.
        #expect(try await screen.find("시간 다시 고르기").accessibilityFrame.maxY < pickerButtonY)
        try await screen.tap("7장 모두 밀기")
        try await waitUntil { stored.count == 1 }
        #expect(stored.first?.0 == -540 && stored.first?.1 == target)
    }
}
