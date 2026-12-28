import Foundation
import Testing
import UIKit
@testable import Chaenpics

let rollIds: Set<Photo.ID> = ["photo-40", "photo-41", "photo-42", "photo-43", "photo-52", "photo-53", "photo-54"]

func gmtDay(_ day: String) throws -> Date { try Date("\(day)T00:00:00Z", strategy: .iso8601) }

extension Photo {
    /// `Photo`는 롤 정보를 바꿀 수 없어, 목데이터처럼 JSON으로 다시 읽어 만든다.
    func changing(id: String, _ values: [String: Any?]) throws -> Photo {
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any])
        json["id"] = id
        for (key, value) in values { json[key] = value }
        return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: json))
    }
}

struct FilmRollTests {
    private let photos: [Photo]
    private let film: Photo

    init() throws {
        photos = try MockLibrary.load().photos
        film = try #require(photos.first { $0.id == "photo-40" })
    }

    @Test("여러 폴더로 나뉜 롤일 때, 같은 롤의 사진만 한 롤로 묶고 롤 번호가 없는 사진은 빠져야 한다")
    func groupsAcrossFolders() {
        #expect(Set(FilmRoll.grouped(photos).map(\.photoIds)) == [rollIds, ["photo-59", "photo-60"]])
    }

    @Test("번호만 같거나 휴지통에 있는 사진일 때, 다른 롤의 사진은 섞이지 않아야 한다")
    func keepsOtherRollsOut() throws {
        let day: TimeInterval = 86_400
        let imported = film.importedAt.timeIntervalSinceReferenceDate
        let others = [
            try film.changing(id: "other-film", ["filmStock": "Gold 200"]),
            try film.changing(id: "no-film", ["filmStock": nil]),
            try film.changing(id: "other-number", ["rollNo": "08"]),
            try film.changing(id: "empty-number", ["rollNo": ""]),
            try film.changing(id: "year-later", ["importedAt": imported + day * 365]),
            try film.changing(id: "year-before", ["importedAt": imported - day * 365]),
            try film.changing(id: "day-later", ["importedAt": imported + day]),
            try film.changing(id: "trashed", ["deletedAt": imported]),
        ]
        let rolls = FilmRoll.grouped(photos + others)

        #expect(rolls.first { $0.photoIds.contains("photo-40") }?.photoIds == rollIds)
        for other in others.dropLast() where other.id != "empty-number" {
            #expect(rolls.first { $0.photoIds.contains(other.id) }?.photoIds == [other.id], "\(other.id)")
        }
        #expect(!rolls.contains { $0.photoIds.contains("trashed") || $0.photoIds.contains("empty-number") })
    }

    @Test("가져오기가 밤새 멈췄다 이어졌을 때, 한 롤로 묶여야 한다")
    func joinsPausedImport() throws {
        let late = try film.changing(
            id: "late", ["importedAt": film.importedAt.addingTimeInterval(60 * 60 * 10).timeIntervalSinceReferenceDate]
        )
        #expect(FilmRoll.grouped(photos + [late]).contains { $0.photoIds == rollIds.union(["late"]) })
    }
}

@MainActor
struct RollDateEditTests {
    private let library: MockLibrary
    private let base: MockPhotoRepository
    private let roll: FilmRoll

    init() throws {
        library = try .load()
        base = MockPhotoRepository(library: library)
        roll = try #require(FilmRoll.grouped(library.photos).first { $0.photoIds == rollIds })
    }

    @Test("받침이 있는 날로 바꾼 기록일 때, 알림과 되돌리기 글의 조사는 \"으로\"여야 한다")
    func dateChangeParticle() {
        let roll = DateChange(id: "c1", rollNo: "07", photoIds: rollIds, action: .day("2026.10.03"))
        #expect(roll.summary == "롤 7장을 2026.10.03으로 바꿨어요")
        #expect(roll.undoDetail == "롤 07의 사진 7장을 모두 2026.10.03으로 바꾸기 전의 날짜로 되돌려요")
        let one = DateChange(id: "c2", rollNo: nil, photoIds: ["photo-01"], action: .day("2026.10.05"))
        #expect(one.summary == "이 사진을 2026.10.05로 바꿨어요")
    }

    @Test("롤의 날짜를 바꿨다가 되돌렸을 때, 롤의 사진만 시각을 지킨 채 바뀌고 모두 바꾸기 전의 서로 다른 값으로 돌아와야 한다")
    func movesAndRestoresWholeRoll() async throws {
        // 한 장은 바꾼 날짜가 없고, 한 장은 현지 자정 근처라 UTC 날짜가 다르고, 한 장은 다른 나라에서 찍었다.
        var library = library
        library.photos = try library.photos.map { photo in
            switch photo.id {
            case "photo-41": try photo.changing(id: photo.id, ["takenAtOverride": nil])
            case "photo-42":
                try photo.changing(id: photo.id, ["takenAtOverride": Date("2026-10-02T15:10:00Z", strategy: .iso8601).timeIntervalSinceReferenceDate])
            case "photo-43": try photo.changing(id: photo.id, ["tzOffset": -600])
            default: photo
            }
        }
        let base = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: base)
        let loader = PhotoLibrary.loader(repository: base, editor: editor)
        await loader.load()
        let before = try await base.allPhotos()

        try await editor.moveRoll(of: "photo-40", to: try gmtDay("2026-10-05"), confirmed: roll)
        loader.applySavedEdits()
        let moved = try await base.allPhotos()
        for (old, new) in zip(before, moved) {
            guard rollIds.contains(new.id) else {
                #expect(new == old)
                continue
            }
            #expect(new.localDay(of: new.takenAt) == "2026-10-05")
            let timeOfDay = { (photo: Photo) in photo.localClock.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400) }
            #expect(timeOfDay(new) == timeOfDay(old))
            #expect(loader.value?.info(of: new.id)?.photo == new)
        }

        let change = try #require(editor.lastDateChange(of: "photo-54"))
        #expect(change.action == .day("2026.10.05"))
        #expect(editor.lastDateChange(of: "photo-59") == nil)
        try await editor.undo(change)
        loader.applySavedEdits()
        #expect(try await base.allPhotos() == before)
        for old in before { #expect(loader.value?.info(of: old.id)?.photo == old) }
        #expect(editor.dateChanges.isEmpty)
    }

    @Test("하루에 스캔한 롤을 옮겼을 때, 찍은 순서가 그대로여야 한다")
    func keepsOrder() async throws {
        var library = library
        for index in library.photos.indices { library.photos[index].takenAtOverride = nil }
        let base = MockPhotoRepository(library: library)
        let order = { (photos: [Photo]) in
            photos.filter { rollIds.contains($0.id) }.sorted { $0.takenAt < $1.takenAt }.map(\.id)
        }
        let before = order(try await base.allPhotos())

        try await PhotoEditor(repository: base).moveRoll(of: "photo-40", to: try gmtDay("2026-10-02"), confirmed: roll)
        #expect(order(try await base.allPhotos()) == before)
    }

    @Test("확인한 뒤에 롤의 사진이 휴지통으로 갔을 때, 아무것도 바꾸지 않고 지금 롤을 알려야 한다")
    func changedRollStopsEdit() async throws {
        var library = library
        let index = try #require(library.photos.firstIndex { $0.id == "photo-41" })
        library.photos[index].deletedAt = .now
        let base = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: base)
        let before = try await base.allPhotos()

        let error = await #expect(throws: RollChangedError.self) {
            try await editor.moveRoll(of: "photo-40", to: try gmtDay("2026-10-05"), confirmed: roll)
        }
        #expect(error?.roll.photoIds == rollIds.subtracting(["photo-41"]))
        await #expect(throws: PhotoRepositoryError.photoNotFound("photo-41")) {
            try await editor.moveRoll(of: "photo-41", to: try gmtDay("2026-10-05"), confirmed: roll)
        }
        #expect(try await base.allPhotos() == before)
        #expect(editor.savedEdits.isEmpty && editor.dateChanges.isEmpty)
    }

    @Test("바꾼 뒤 한 장의 날짜를 또 바꿨을 때, 하나도 되돌리지 않고 그 사진을 알리며 되돌릴 기록은 남아야 한다")
    func laterEditStopsUndo() async throws {
        let editor = PhotoEditor(repository: base)
        try await editor.moveRoll(of: "photo-40", to: try gmtDay("2026-10-05"), confirmed: roll)
        try await editor.save(PhotoEdits(takenAtOverride: .clear), for: "photo-42")
        let before = try await base.allPhotos()
        let change = try #require(editor.lastDateChange(of: "photo-40"))

        await #expect(throws: PhotoRepositoryError.changedLater(["photo-42"])) { try await editor.undo(change) }
        #expect(try await base.allPhotos() == before)
        #expect(editor.dateChanges == [change])
    }

    @Test("같은 롤을 두 번 바꿨을 때, 마지막 것부터 차례로 되돌려 처음 값까지 돌아와야 한다")
    func undoesInReverse() async throws {
        let editor = PhotoEditor(repository: base)
        let before = try await base.allPhotos()
        for day in ["2026-10-05", "2026-10-09"] {
            try await editor.moveRoll(of: "photo-40", to: try gmtDay(day), confirmed: roll)
        }
        for day in ["2026.10.09", "2026.10.05"] {
            let change = try #require(editor.lastDateChange(of: "photo-40"))
            #expect(change.action == .day(day))
            try await editor.undo(change)
        }
        #expect(try await base.allPhotos() == before)
    }

    @Test("되돌린 뒤 응답만 받지 못해 다시 눌렀을 때, 되돌아간 값이 화면에 나오고 기록이 없어져야 한다")
    func lostUndoResponse() async throws {
        let editor = PhotoEditor(repository: base)
        let loader = PhotoLibrary.loader(repository: base, editor: editor)
        await loader.load()
        try await editor.moveRoll(of: "photo-40", to: try gmtDay("2026-10-05"), confirmed: roll)
        let change = try #require(editor.lastDateChange(of: "photo-40"))
        _ = try await base.undoChange(id: change.id, confirmedCount: 7)

        try await editor.undo(change)
        loader.applySavedEdits()
        for photo in library.photos { #expect(loader.value?.info(of: photo.id)?.photo == photo) }
        #expect(editor.dateChanges.isEmpty)
    }
}

@MainActor
struct RollDateFormTests {
    private let photo: Photo
    private let roll: FilmRoll

    init() throws {
        let photos = try MockLibrary.load().photos
        photo = try #require(photos.first { $0.id == "photo-40" })
        roll = try #require(FilmRoll.grouped(photos).first { $0.photoIds == rollIds })
    }

    @Test("장 수를 확인하지 않았을 때, 저장하지 않아야 한다")
    func needsConfirmation() async {
        let form = RollDateForm(photo: photo, roll: roll)
        var stored = 0
        #expect(await form.save { _, _ in stored += 1 } == false)
        form.confirm()
        form.pickAgain()
        #expect(await form.save { _, _ in stored += 1 } == false)
        #expect(stored == 0)
    }

    @Test("모든 사진이 이미 고른 날짜일 때만, 바꿀 수 없어야 한다")
    func needsDifferentDay() throws {
        // photo-40은 이미 10월 2일이지만 롤에는 3일에 찍은 사진도 있다.
        #expect(RollDateForm(photo: photo, roll: roll).canConfirm)
        #expect(RollDateForm(photo: photo, roll: roll).mergedDaysNotice?.hasPrefix("지금은 2026.10.02부터 2026.10.03까지") == true)

        let oneDay = FilmRoll(rollNo: "07", photos: roll.photos.filter { $0.localDay(of: $0.takenAt) == "2026-10-02" })
        let form = RollDateForm(photo: photo, roll: oneDay)
        #expect(!form.canConfirm && form.mergedDaysNotice == nil)
        form.day = try gmtDay("2026-10-05")
        #expect(form.canConfirm)
    }

    @Test("저장하는 중에 다시 눌렀을 때, 한 번만 저장하고 날짜를 다시 고를 수 없어야 한다", .timeLimit(.minutes(1)))
    func savesOnce() async {
        let gate = Gate()
        let form = RollDateForm(photo: photo, roll: roll)
        form.confirm()
        let saving = Task { await form.save { _, _ in _ = await gate.enter() } }
        await gate.waitForCalls(1)

        #expect(await form.save { _, _ in _ = await gate.enter() } == false)
        form.pickAgain()
        #expect(form.isSaving && form.isConfirming)
        await gate.open(1)
        #expect(await saving.value)
        // 저장한 뒤 시트가 내려가는 동안 누른 것.
        #expect(await form.save { _, _ in _ = await gate.enter() } == false)
        #expect(await gate.calls == 1)
    }

    @Test("저장에 실패했을 때, 고른 날짜가 남고 이유를 알리며 그대로 다시 저장할 수 있어야 한다")
    func failureKeepsDay() async throws {
        let form = RollDateForm(photo: photo, roll: roll)
        let day = try gmtDay("2026-10-05")
        form.day = day
        form.confirm()

        #expect(await form.save { _, _ in throw URLError(.timedOut) } == false)
        #expect(form.errorMessage == "날짜를 바꾸지 못했어요. 다시 시도해 주세요")
        #expect(form.day == day && form.isConfirming)
        var stored: [Date] = []
        #expect(await form.save { day, _ in stored.append(day) })
        #expect(stored == [day])
    }

    @Test("롤의 사진이 달라졌을 때, 고른 날짜는 남고 새 장 수로 다시 확인받아야 한다")
    func changedRollNeedsNewConfirmation() async throws {
        let form = RollDateForm(photo: photo, roll: roll)
        let day = try gmtDay("2026-10-05")
        form.day = day
        form.confirm()
        let smaller = FilmRoll(rollNo: "07", photos: Array(roll.photos.dropLast()))

        #expect(await form.save { _, _ in throw RollChangedError(roll: smaller) } == false)
        #expect(form.errorMessage == "롤의 사진이 7장에서 6장으로 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요")
        #expect(!form.isConfirming && form.day == day)
        form.confirm()
        var confirmed: [FilmRoll] = []
        #expect(await form.save { _, roll in confirmed.append(roll) })
        #expect(confirmed == [smaller])
    }

    @Test("지우는 중인 사진이 섞였을 때, 이유를 알리고 다시 저장할 수 없어야 한다")
    func purgingStopsRetry() async {
        let form = RollDateForm(photo: photo, roll: roll)
        form.confirm()
        #expect(await form.save { _, _ in throw PhotoRepositoryError.photoPurging(["photo-41"]) } == false)
        #expect(form.errorMessage == "완전히 지우는 중인 사진이 있어 롤의 날짜를 바꿀 수 없어요")
        #expect(!form.canPickAgain && !form.canConfirm)
        #expect(await form.save { _, _ in } == false)
    }

    @Test("되돌리지 못했을 때, 이유와 나중에 바꾼 사진을 알리고 저장 중에는 한 번만 실행해야 한다", .timeLimit(.minutes(1)))
    func undoFailures() async {
        let form = UndoForm(laterChange: DateChange.laterChange)
        let names = ["photo-41": "roll07_15.jpg"]
        _ = await form.undo(with: { throw URLError(.timedOut) }, fileName: { names[$0] })
        #expect(form.errorMessage == "되돌리지 못했어요. 다시 시도해 주세요")
        _ = await form.undo(
            with: { throw PhotoRepositoryError.changedLater(["photo-41", "photo-42"]) }, fileName: { names[$0] }
        )
        #expect(form.errorMessage == "그 뒤에 날짜나 시간을 또 바꾼 사진이 2장 있어 하나도 되돌리지 않았어요\nroll07_15.jpg\n휴지통에 있는 사진")

        let gate = Gate()
        let saving = Task { await form.undo(with: { _ = await gate.enter() }, fileName: { _ in nil }) }
        await gate.waitForCalls(1)
        #expect(await form.undo(with: { _ = await gate.enter() }, fileName: { _ in nil }) == false)
        await gate.open(1)
        #expect(await saving.value)
        #expect(await form.undo(with: { _ = await gate.enter() }, fileName: { _ in nil }) == false)
        #expect(await gate.calls == 1)
    }

    @Test("되돌리려는 사진을 지우는 중일 때, 이유를 알리고 다시 되돌릴 수 없어야 한다")
    func purgingStopsUndo() async {
        let form = UndoForm(laterChange: DateChange.laterChange)
        _ = await form.undo(with: { throw PhotoRepositoryError.photoPurging(["photo-41"]) }, fileName: { _ in nil })
        #expect(!form.canUndo && form.errorMessage == "완전히 지우는 중인 사진이 있어 되돌릴 수 없어요")
    }
}

@MainActor
struct RollDateSheetTests {
    @Test("날짜를 고르고 눌렀을 때, 장 수를 보여주고 확인을 눌러야만 확인한 롤로 저장해야 한다", .timeLimit(.minutes(1)))
    func confirmsCount() async throws {
        let photos = try MockLibrary.load().photos
        let photo = try #require(photos.first { $0.id == "photo-40" })
        let roll = try #require(FilmRoll.grouped(photos).first { $0.photoIds == rollIds })
        var stored: [(Date, FilmRoll)] = []
        let screen = try HostedScreen(RollDateSheet(form: RollDateForm(photo: photo, roll: roll), showShift: {}) { stored.append(($0, $1)) })
        try await waitUntil { screen.window.descendant(UIDatePicker.self) != nil }
        let picker = try #require(screen.window.descendant(UIDatePicker.self))
        picker.date = try Date("2026-10-05T12:00:00Z", strategy: .iso8601)
        picker.sendActions(for: .valueChanged)

        let pickerButtonY = try await screen.find("이 날짜로 바꾸기").accessibilityFrame.minY
        try await screen.tap("이 날짜로 바꾸기")
        try await screen.find("롤 07의 사진 7장을 모두 2026.10.05로 바꿔요. 시각은 사진마다 그대로예요")
        try await screen.find("지금은 2026.10.02부터 2026.10.03까지 나뉘어 있어요. 하루로 모으면 찍은 순서가 달라질 수 있어요")
        #expect(stored.isEmpty)
        // 같은 곳을 두 번 이어 눌러도 확인 버튼에 닿지 않는다.
        #expect(try await screen.find("날짜 다시 고르기").accessibilityFrame.maxY < pickerButtonY)
        try await screen.tap("7장 모두 바꾸기")
        try await waitUntil { stored.count == 1 }
        #expect(stored.first?.0.gmtDay == "2026-10-05")
        #expect(stored.first?.1 == roll)
    }
}
