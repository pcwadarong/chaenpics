import Foundation
import SwiftUI
import Testing
@testable import Chaenpics

private let day: TimeInterval = 24 * 60 * 60

/// 테스트가 직접 옮기는 지금 시각.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ date: Date) { current = date }
    var now: Date { lock.withLock { current } }
    func advance(_ interval: TimeInterval) { lock.withLock { current += interval } }
}

/// 목데이터를 가져온 지 얼마 안 된 때. 받은 편지함의 사진은 아직 잠겨 있고 `간직`의 사진은 잠금이 풀려 있다.
private let today = try! Date("2026-12-21T03:00:00Z", strategy: .iso8601)
private let locked: Set<Photo.ID> = ["photo-01", "photo-02"]
private let unlocked: Set<Photo.ID> = ["photo-55", "photo-56", "photo-57"]

private extension MockPhotoRepository {
    func trash(_ ids: Set<Photo.ID>) async throws {
        _ = try await trashPhotos(ids, confirmedCount: ids.count, changeId: PhotoChange.newId())
    }

    func restore(_ ids: Set<Photo.ID>) async throws {
        _ = try await restorePhotos(ids, confirmedCount: ids.count, changeId: PhotoChange.newId())
    }

    func target(_ ids: Set<Photo.ID>) async throws -> PurgeTarget {
        PurgeTarget(photos: try await trashedPhotos().filter { ids.contains($0.id) })
    }

    var trashedIds: Set<Photo.ID> {
        get async throws { Set(try await trashedPhotos().map(\.id)) }
    }
}

/// 목 저장소가 서버의 `GET /photos/trash`, `POST /photos/restore`, `POST /photos/purge`와 같은 약속을 지키는지.
struct MockTrashScreenRouteTests {
    private let clock = Clock(today)
    private let repository: MockPhotoRepository

    init() throws {
        repository = MockPhotoRepository(library: try .load(), purgeWait: 0, now: { [clock] in clock.now })
    }

    @Test("확인한 장 수, 휴지통 여부, 버린 시각 중 하나라도 다를 때, 하나도 지우지 않고 비우기 요청도 남기지 않아야 한다")
    func rejectsWholePurge() async throws {
        try await repository.trash(unlocked)
        let seen = try await repository.target(unlocked).deletedAtById
        let one = seen.filter { $0.key == "photo-55" }
        await #expect(throws: PhotoRepositoryError.confirmationRequired(targetCount: 1)) {
            try await repository.purgePhotos(one, confirmedCount: 0)
        }
        await #expect(throws: PhotoRepositoryError.photoNotFound("none")) {
            try await repository.purgePhotos(one.merging(["none": today]) { $1 }, confirmedCount: 2)
        }
        clock.advance(60)
        try await repository.restore(["photo-56"])
        await #expect(throws: PhotoRepositoryError.notInTrash(["photo-56"])) {
            try await repository.purgePhotos(seen, confirmedCount: 3)
        }
        try await repository.trash(["photo-56"])
        await #expect(throws: PhotoRepositoryError.trashedAgain(["photo-56"])) {
            try await repository.purgePhotos(seen, confirmedCount: 3)
        }
        let trashed = try await repository.trashedPhotos()
        #expect(Set(trashed.map(\.id)) == unlocked && trashed.allSatisfy { $0.purgeRequestedAt == nil })
    }

    @Test("올린 지 30일이 안 된 사진을 비웠을 때, 비우기를 기다리며 남아 있고 복구하면 요청이 취소돼야 한다")
    func lockedPhotoRemains() async throws {
        try await repository.trash(locked.union(unlocked))
        let target = try await repository.target(["photo-01", "photo-55"])
        let result = try await repository.purgePhotos(target.deletedAtById, confirmedCount: 2)
        #expect(result == PurgeResult(purgedIds: ["photo-55"], failed: ["photo-01": .originalRemains]))
        #expect(try await repository.trashedIds == ["photo-01", "photo-02", "photo-56", "photo-57"])
        let remaining = try #require(try await repository.trashedPhotos().first { $0.id == "photo-01" })
        #expect(remaining.purgeRequestedAt != nil && remaining.purgeError == .originalRemains)

        try await repository.restore(["photo-01"])
        try await repository.trash(["photo-01"])
        #expect(try await repository.trashedPhotos().first { $0.id == "photo-01" }?.purgeRequestedAt == nil)
    }

    @Test("한 번에 25장을 넘겨 비웠을 때, 나머지는 시도하지 않았다고 알리고 남아 있어야 한다")
    func purgesUpToLimit() async throws {
        clock.advance(60 * day)
        let ids = Set(try await repository.allPhotos().prefix(30).map(\.id))
        try await repository.trash(ids)
        let result = try await repository.purgePhotos(try await repository.target(ids).deletedAtById, confirmedCount: 30)
        #expect(result.purgedIds.count == 25 && result.failed.isEmpty && result.notAttemptedCount == 5)
        #expect(try await repository.trashedIds == ids.subtracting(result.purgedIds))
    }

    @Test("복구한 것을 되돌렸을 때, 예전 시각이 아니라 지금부터 30일을 세야 한다")
    func undoneRestoreStartsOver() async throws {
        try await repository.trash(["photo-01"])
        clock.advance(40 * day)
        let change = try await repository.restorePhotos(["photo-01", "photo-02"], confirmedCount: 2, changeId: "1")
        #expect(change.changedCount == 1)
        _ = try await repository.undoChange(id: "1", confirmedCount: nil)
        #expect(try await repository.trashedPhotos().map(\.deletedAt) == [clock.now])
    }

    @Test("버린 사진 중 하나를 완전히 지웠을 때, 버린 것을 되돌리면 그 사진을 알리고 하나도 바꾸지 않아야 한다")
    func purgedPhotoStopsUndo() async throws {
        _ = try await repository.trashPhotos(unlocked, confirmedCount: 3, changeId: "1")
        _ = try await repository.purgePhotos(try await repository.target(["photo-56"]).deletedAtById, confirmedCount: 1)
        await #expect(throws: PhotoRepositoryError.changedLater(["photo-56"])) {
            try await repository.undoChange(id: "1", confirmedCount: 3)
        }
        #expect(try await repository.trashedIds == ["photo-55", "photo-57"])
    }
}

struct TrashContentsTests {
    private let photos: [Photo]

    init() throws { photos = try MockLibrary.load().photos }

    private func trashed(_ index: Int, daysAgo: Double) -> TrashedPhoto {
        TrashedPhoto(photo: photos[index], deletedAt: today.addingTimeInterval(-daysAgo * day))
    }

    @Test("버린 지 30일이 되는 순간까지만 남은 날이 있고, 그 뒤에는 곧 지워진다고 알려야 한다")
    func daysLeft() {
        let expected: [(Double, TrashedPhoto.Status)] = [
            (-0.01, .daysLeft(30)), (0, .daysLeft(30)), (0.5, .daysLeft(30)), (1, .daysLeft(29)), (29, .daysLeft(1)), (29.9, .daysLeft(1)),
            (30, .overdue), (31, .overdue),
        ]
        for (daysAgo, status) in expected { #expect(trashed(0, daysAgo: daysAgo).status(at: today) == status, "\(daysAgo)") }
    }

    @Test("여러 상태가 섞였을 때, 최근에 버린 사진부터 나오고 비우기 상태인 사진은 아래에 이유와 함께 나와야 한다")
    func sections() {
        var requested = trashed(3, daysAgo: 0)
        requested.purgeRequestedAt = today
        requested.purgeError = .originalRemains
        let purging = TrashedPhoto(photo: photos[4], deletedAt: today, purgeRequestedAt: today, isPurging: true)
        let missing = TrashedPhoto(photo: photos[5], deletedAt: today, purgeRequestedAt: today, purgeError: .originalMissing)
        let trash = TrashContents(
            photos: [trashed(0, daysAgo: 31), purging, trashed(1, daysAgo: 2.2), requested, trashed(2, daysAgo: 2.1), missing, trashed(6, daysAgo: 0)],
            readAt: today
        )
        #expect(trash.sections.map { "\($0.header!.day) \($0.header!.places)".trimmingCharacters(in: .whitespaces) } == [
            "30일 남음", "28일 남음", "30일이 지남 곧 완전히 지워져요", "원본을 찾지 못함 복구해도 사진 정보만 돌아와요",
            "비우기를 기다리는 중 복구하면 취소돼요", "완전히 지우는 중 복구할 수 없어요",
        ])
        #expect(trash.sections[1].cells.map(\.id) == [photos[2].id, photos[1].id])
        #expect(trash.selectableCells.count == 6 && !trash.selectableCells.contains { $0.id == purging.id })
    }

    @Test("비운 결과에 이유가 섞였을 때, 지운 장 수와 남은 이유를 각각 알려야 한다")
    func resultMessages() {
        let result = PurgeResult(
            purgedIds: ["a", "b"], failed: ["c": .originalRemains, "d": .unconfirmed, "e": .recordFailed, "f": .originalMissing],
            notAttemptedCount: 1_200
        )
        #expect(result.messages == [
            "사진 2장을 완전히 지웠어요",
            "1장은 아직 남아 있어요. 올린 지 30일이 안 된 사진은 잠금이 풀린 뒤에 지워지고, 그 전엔 복구할 수 있어요",
            "1,200장은 이번에 지우지 못했고 다음 차례에 이어서 지워져요",
            "2장은 아직 지우는 중이라 복구할 수 없어요",
            "1장은 저장소에서 원본을 찾지 못해 사진 정보를 남겨 뒀어요",
        ])
        #expect(result.title == "일부만 지웠어요")
        #expect(PurgeResult(purgedIds: [], failed: ["c": .originalRemains]).title == "아직 지우지 못했어요")
        #expect(PurgeResult(purgedIds: ["a"], notAttemptedCount: 1).title == "일부만 지웠어요")
        #expect(PurgeResult(purgedIds: ["a"]).title == "모두 지웠어요")
    }

    @Test("비우기를 요청하고 기다리는 사진은, 남은 시간을 올림해 보여주고 곧 지워질 사진이 위에 와야 한다")
    func waitingSections() {
        func waiting(_ index: Int, hoursLeft: Double) -> TrashedPhoto {
            var photo = trashed(index, daysAgo: 0)
            photo.purgeRequestedAt = today.addingTimeInterval(hoursLeft * 3600 - day)
            photo.purgeAfter = today.addingTimeInterval(hoursLeft * 3600)
            return photo
        }
        #expect(waiting(0, hoursLeft: 24).status(at: today) == .purgeWaiting(hours: 24))
        #expect(waiting(0, hoursLeft: 0.2).status(at: today) == .purgeWaiting(hours: 1))
        // 기한이 지났는데 남아 있으면 앱이 다시 요청할 사진이다.
        #expect(waiting(0, hoursLeft: 0).status(at: today) == .purgeRequested)
        #expect(waiting(0, hoursLeft: -3).status(at: today) == .purgeRequested)

        let trash = TrashContents(photos: [waiting(0, hoursLeft: 23.5), waiting(1, hoursLeft: 2), waiting(2, hoursLeft: -1)], readAt: today)
        #expect(trash.sections.map { "\($0.header!.day) \($0.header!.places)" } == [
            "2시간 뒤 완전히 지워짐 복구하면 취소돼요", "24시간 뒤 완전히 지워짐 복구하면 취소돼요", "비우기를 기다리는 중 복구하면 취소돼요",
        ])
    }

    @Test("요청만 남고 기다리는 결과는, 지우지 못했다고 하지 않고 24시간 뒤에 지운다고 알려야 한다")
    func waitingResult() {
        let requested = PurgeResult(waitingCount: 3)
        #expect(requested.title == "24시간 뒤에 지워요")
        #expect(requested.messages == ["사진 3장은 24시간 뒤에 완전히 지워져요. 그 전에 복구하면 취소돼요"])
        #expect(PurgeResult(purgedIds: ["a"], waitingCount: 1).title == "일부만 지웠어요")
        #expect(PurgeResult(failed: ["c": .originalRemains], waitingCount: 1).title == "아직 지우지 못했어요")
    }

    @Test("확인 알림창은, 24시간을 기다린 사진만 바로 지워진다고 하고 나머지는 30일이 지났어도 24시간 뒤 되돌릴 수 없게 된다고 해야 한다")
    func confirmNote() {
        var due = trashed(0, daysAgo: 2)
        due.purgeAfter = today
        var waiting = trashed(1, daysAgo: 2)
        waiting.purgeAfter = today.addingTimeInterval(1)
        #expect(PurgeTarget(photos: [due]).note(at: today) == PurgeAlert.irreversibleNote)
        #expect(
            PurgeTarget(photos: [due, waiting, trashed(3, daysAgo: 2)]).note(at: today)
                == "사진 1장은 바로, 나머지는 24시간 뒤에 원본까지 지워져 되돌릴 수 없어요. 기다리는 동안 복구하면 취소돼요"
        )
        #expect(PurgeTarget(photos: [trashed(2, daysAgo: 2)]).note(at: today) == PurgeAlert.waitNote)
        // 서버가 30일 조건으로 바로 지우지 않는다(api/src/jobs/purgeTrash.ts `requestedOnly`).
        #expect(PurgeTarget(photos: [trashed(4, daysAgo: 40)]).note(at: today) == PurgeAlert.waitNote)
        #expect(PurgeAlert.waitNote == "24시간 뒤에 원본까지 지워져 되돌릴 수 없어요. 그 전에 복구하면 취소돼요")
    }
}

/// 목 저장소가 서버처럼 "비우기"를 요청한 지 24시간이 넘어야 지우는지, 앱이 그 뒤에 다시 요청하는지.
@MainActor
struct PurgeWaitTests {
    private let clock = Clock(today)
    private let repository: MockPhotoRepository
    private let ids: Set<Photo.ID> = ["photo-55", "photo-56"]

    init() throws {
        repository = MockPhotoRepository(library: try .load(), now: { [clock] in clock.now })
    }

    private func purge() async throws -> PurgeResult {
        try await repository.purgePhotos(try await repository.target(ids).deletedAtById, confirmedCount: ids.count)
    }

    @Test("처음 요청했을 때 아무것도 지우지 않고, 정확히 24시간에도 아직이며, 1초가 더 지나면 지워야 한다")
    func waitsOneDay() async throws {
        try await repository.trash(ids)
        #expect(try await purge() == PurgeResult(waitingCount: 2))
        #expect(try await repository.trashedPhotos().filter { ids.contains($0.id) }.allSatisfy { $0.purgeAfter == today.addingTimeInterval(day) })

        clock.advance(day)
        #expect(try await purge() == PurgeResult(waitingCount: 2))
        clock.advance(1)
        #expect(try await purge() == PurgeResult(purgedIds: ids))
        #expect(try await repository.trashedIds.isDisjoint(with: ids))
    }

    @Test("기다리는 동안 복구했다가 다시 버리고 요청했을 때, 24시간을 처음부터 다시 기다려야 한다")
    func restoreCancels() async throws {
        try await repository.trash(ids)
        _ = try await purge()
        try await repository.restore(ids)
        clock.advance(2 * day)
        try await repository.trash(ids)

        #expect(try await repository.trashedPhotos().filter { ids.contains($0.id) }.allSatisfy { $0.purgeAfter == nil })
        #expect(try await purge() == PurgeResult(waitingCount: 2))
    }

    @Test("앱을 열었을 때, 24시간이 지난 사진만 다시 요청해 지우고 요청하지 않은 사진과 기다리는 사진은 남겨야 한다")
    func finishesDuePurges() async throws {
        let editor = PhotoEditor(repository: repository)
        try await repository.trash(ids.union(["photo-57"]))
        _ = try await purge()

        await editor.finishDuePurges(at: clock.now)
        #expect(try await repository.trashedIds.isSuperset(of: ids))

        clock.advance(day + 1)
        await editor.finishDuePurges(at: clock.now)
        #expect(try await repository.trashedIds == ["photo-57"])
    }

    @Test("지우다 멈춰 표시가 남은 사진이 있을 때, 기한이 지났으면 다시 요청해서 1시간 뒤에는 서버가 이어받아 지워야 한다")
    func resendsStalledPurge() async throws {
        let editor = PhotoEditor(repository: repository)
        try await repository.trash(ids)
        _ = try await purge()
        clock.advance(day + 1)
        await repository.startPurging(["photo-55"])

        await editor.finishDuePurges(at: clock.now)
        #expect(try await repository.trashedIds == ["photo-55"])

        clock.advance(60 * 60 + 1)
        await editor.finishDuePurges(at: clock.now)
        #expect(try await repository.trashedIds.isEmpty)
    }

    @Test("기한이 지난 사진이 한 요청에 받는 5,000장을 넘을 때, 나눠 보내고 앞 묶음이 모두 잠겨 있어도 뒤 묶음을 지워야 한다")
    func splitsLargeDuePurge() async throws {
        var library = try MockLibrary.load()
        let lockedPhoto = try #require(library.photos.first { $0.id == "photo-01" })
        let deletedAt = today.timeIntervalSinceReferenceDate
        let lockedIds = (0..<5_000).map { "locked-\($0)" }
        library.photos.insert(contentsOf: try lockedIds.map { try lockedPhoto.changing(id: $0, ["deletedAt": deletedAt]) }, at: 0)
        let repository = MockPhotoRepository(library: library, now: { [clock] in clock.now })
        try await repository.trash(["photo-55"])
        for requested in [Set(lockedIds), ["photo-55"]] {
            _ = try await repository.purgePhotos(try await repository.target(requested).deletedAtById, confirmedCount: requested.count)
        }
        clock.advance(day + 1)

        await PhotoEditor(repository: repository).finishDuePurges(at: clock.now)
        #expect(try await repository.trashedIds == Set(lockedIds))
    }
}

@MainActor
struct RestoreTests {
    private let library: MockLibrary
    private let base: MockPhotoRepository

    init() throws {
        library = try .load()
        base = MockPhotoRepository(library: library, purgeWait: 0)
    }

    private func restore(_ ids: Set<Photo.ID>) -> BatchTarget {
        BatchTarget(action: .restore, photos: library.photos.filter { ids.contains($0.id) })
    }

    @Test("고른 사진을 복구했을 때, 홈과 원래 폴더에 바로 보이고 휴지통에서 빠지며 되돌리면 다시 휴지통에 있어야 한다")
    func restoresToOriginalFolder() async throws {
        let before = try await base.allPhotos()
        let editor = PhotoEditor(repository: base)
        try await base.trash(unlocked.union(locked))
        let home = FolderHomeModel(repository: base, editor: editor).loader
        let keep = FolderDetailModel(folderId: "folder-keep", repository: base, editor: editor).loader
        let trash = Loader(editor: editor) { [base] in TrashContents(photos: try await base.trashedPhotos(), readAt: .now) }
        await home.load()
        await keep.load()
        await trash.load()
        #expect(home.value?.photoCount == 55 && keep.value?.photoCount == 3)

        let form = BatchForm(target: restore(unlocked), editor: editor)
        #expect(form.target.detail == "고른 사진 3장을 원래 있던 폴더로 되돌려요" && form.target.confirmTitle == "3장 복구하기")
        #expect(await form.save())
        #expect(await form.save() == false)
        home.applySavedEdits()
        keep.applySavedEdits()
        trash.applySavedEdits()
        #expect(home.value?.photoCount == 58 && keep.value?.photoCount == 6)
        #expect(Set(trash.value?.photos.map(\.id) ?? []) == locked)
        #expect(try await base.allPhotos() == before.filter { !locked.contains($0.id) })

        let change = try #require(editor.batchChanges.last)
        #expect(change.summary == "사진 3장을 복구했어요" && change.undoTitle == "복구 되돌리기")
        #expect(change.undoDetail == "사진 3장을 모두 다시 휴지통으로 보내요. 남은 날은 30일부터 다시 세요")
        try await editor.undo(change)
        home.applySavedEdits()
        keep.applySavedEdits()
        #expect(home.value?.photoCount == 55 && keep.value?.photoCount == 3)
        #expect(try await base.trashedIds == unlocked.union(locked))
    }

    @Test("폴더를 옮긴 사진을 버렸다가 복구했을 때, 옮기기 전이 아니라 옮긴 뒤의 폴더로 돌아와야 한다")
    func restoresToMovedFolder() async throws {
        let editor = PhotoEditor(repository: base)
        let archive = try #require(library.folders.first { $0.id == "folder-archive" })
        let loaders = ["folder-keep", "folder-archive"].map {
            FolderDetailModel(folderId: $0, repository: base, editor: editor).loader
        }
        for loader in loaders { await loader.load() }
        let counts = loaders.map { $0.value?.photoCount ?? 0 }
        var photos = library.photos.filter { $0.id == "photo-55" }
        for action in [BatchTarget.Action.move(to: archive), .trash, .restore] {
            if action == .trash { photos = [try await base.photo(id: "photo-55")] }
            #expect(await BatchForm(target: BatchTarget(action: action, photos: photos), editor: editor).save())
        }

        #expect(try await base.photo(id: "photo-55").folderId == archive.id)
        #expect(try await base.trashedIds.isEmpty)
        for loader in loaders { loader.applySavedEdits() }
        #expect(loaders.map { $0.value?.photoCount } == [counts[0] - 1, counts[1] + 1])
    }

    @Test("지우는 중인 사진이 섞였을 때, 하나도 복구하지 않고 이유를 알리며 다시 누를 수 없어야 한다")
    func purgingStopsRestore() async throws {
        try await base.trash(unlocked)
        await base.startPurging(["photo-56"])
        let form = BatchForm(target: restore(unlocked), editor: PhotoEditor(repository: base))
        #expect(await form.save() == false)
        #expect(form.errorMessage == "완전히 지우는 중인 사진은 복구할 수 없어서, 고른 사진을 하나도 복구하지 않았어요. 그 사진을 빼고 다시 골라 주세요")
        #expect(!form.isReady)
        #expect(try await base.trashedIds == unlocked)
    }

    @Test("확인하는 사이에 일부가 휴지통에서 나갔을 때, 복구하지 않고 새 장 수를 다시 확인받아야 한다")
    func changedTargetNeedsNewConfirmation() async throws {
        try await base.trash(unlocked)
        let form = BatchForm(target: restore(unlocked), editor: PhotoEditor(repository: base))
        try await base.restore(["photo-55"])
        #expect(await form.save() == false)
        #expect(form.target.photos.count == 2 && !form.isConfirming)
        #expect(try await base.trashedIds == ["photo-56", "photo-57"])
        form.confirmAgain()
        #expect(await form.save())
        let empty = BatchForm(target: restore(unlocked), editor: PhotoEditor(repository: base))
        #expect(await empty.save() == false)
        #expect(empty.errorMessage == "고른 사진이 모두 이미 휴지통에 없어요")
    }

    @Test("복구나 되돌리기의 응답만 받지 못했을 때, 다시 눌러도 한 번만 바뀌어야 한다")
    func lostResponses() async throws {
        try await base.trash(unlocked)
        let repository = ScriptedRepository(
            base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal }, undoStep: { $0 == 1 ? .succeedThenFail : .normal }
        )
        let editor = PhotoEditor(repository: repository)
        let form = BatchForm(target: restore(unlocked), editor: editor)
        #expect(await form.save() == false)
        #expect(await form.save())
        let change = try #require(editor.batchChanges.last)
        #expect(change.count == 3)
        await #expect(throws: URLError.self) { try await editor.undo(change) }
        try await editor.undo(change)
        #expect(editor.batchChanges.isEmpty)
        guard case .trashed(let ids)? = editor.savedEdits.last else {
            Issue.record("화면에서 빠질 사진을 알리지 않았다")
            return
        }
        #expect(ids == unlocked)
    }
}

/// 되돌릴 수 없는 일이라, 확인한 사진만 확인한 만큼 지우는지 본다.
@MainActor
struct PurgeFormTests {
    private let library: MockLibrary
    private let clock = Clock(today)
    private let base: MockPhotoRepository

    init() throws {
        library = try .load()
        base = MockPhotoRepository(library: library, purgeWait: 0, now: { [clock] in clock.now })
    }

    @Test("고른 사진을 비웠을 때, 고르지 않은 사진과 확인한 뒤에 버린 사진은 그대로여야 한다")
    func purgesOnlyConfirmed() async throws {
        try await base.trash(unlocked)
        let form = PurgeForm(target: try await base.target(["photo-55", "photo-56"]), editor: PhotoEditor(repository: base))
        #expect(form.alert == PurgeAlert(step: .confirm, title: "사진 2장을 완전히 지울까요?", message: PurgeAlert.waitNote))
        try await base.trash(["photo-58"])
        let kept = try await base.allPhotos()

        #expect(await form.purge())
        #expect(form.result == PurgeResult(purgedIds: ["photo-55", "photo-56"]))
        #expect(form.alert == PurgeAlert(step: .result, title: "모두 지웠어요", message: "사진 2장을 완전히 지웠어요"))
        #expect(try await base.trashedIds == ["photo-57", "photo-58"])
        #expect(try await base.allPhotos() == kept)
        #expect(await form.purge() == false)
    }

    @Test("확인하는 사이에 복구하거나 다시 버린 사진이 있을 때, 하나도 지우지 않고 남은 장 수를 다시 확인받아야 한다")
    func changedTargetNeedsNewConfirmation() async throws {
        try await base.trash(unlocked)
        let repository = ScriptedRepository(base: base)
        let form = PurgeForm(target: try await base.target(unlocked), editor: PhotoEditor(repository: repository))
        clock.advance(60)
        try await base.restore(["photo-55", "photo-56"])
        try await base.trash(["photo-56"])

        #expect(await form.purge() == false)
        #expect(form.errorMessage == "고른 사진 3장 중 2장은 휴지통에서 나갔거나 이미 지워졌어요. 남은 1장을 다시 확인해 주세요")
        #expect(form.alert?.step == .failure && form.canConfirmAgain)
        // 이어서 눌러도 새 장 수를 보기 전에는 보내지 않는다.
        #expect(await form.purge() == false)
        #expect(await repository.editCalls.count == 0)
        #expect(try await base.trashedIds == ["photo-56", "photo-57"])

        form.confirmAgain()
        #expect(form.alert == PurgeAlert(step: .confirm, title: "사진 1장을 완전히 지울까요?", message: PurgeAlert.waitNote))
        #expect(await form.purge())
        #expect(try await base.trashedIds == ["photo-56"])
    }

    @Test("천 장이 넘을 때, 묻는 장 수에 천 단위 쉼표가 있어야 한다")
    func questionUsesGroupedCount() throws {
        let photo = TrashedPhoto(photo: try #require(library.photos.first), deletedAt: today)
        #expect(PurgeTarget(photos: Array(repeating: photo, count: 1_234)).question == "사진 1,234장을 완전히 지울까요?")
    }

    @Test("모두 사라져 다시 물을 사진이 없을 때, 다시 확인 없이 닫기만 있어야 한다")
    func nothingLeftToConfirm() async throws {
        try await base.trash(["photo-55"])
        let form = PurgeForm(target: try await base.target(["photo-55"]), editor: PhotoEditor(repository: base))
        try await base.restore(["photo-55"])
        #expect(await form.purge() == false)
        #expect(form.alert == PurgeAlert(step: .failure, title: "비우기", message: "고른 사진이 모두 휴지통에서 나갔거나 이미 지워졌어요"))
        #expect(!form.canConfirmAgain)
    }

    @Test("지우는 중이거나 지운 뒤에 다시 눌렀을 때, 한 번만 보내야 한다", .timeLimit(.minutes(1)))
    func purgesOnce() async throws {
        try await base.trash(unlocked)
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let form = PurgeForm(target: try await base.target(unlocked), editor: PhotoEditor(repository: repository))
        let purging = Task { await form.purge() }
        await repository.editGate.waitForCalls(1)
        #expect(form.isSaving && form.alert == nil)
        #expect(await form.purge() == false)
        await repository.editGate.open(1)
        #expect(await purging.value)
        form.confirmAgain()
        #expect(await form.purge() == false)
        #expect(await repository.editCalls.count == 1)
    }

    @Test("지웠는데 응답만 받지 못했을 때, 그대로 다시 보내지 않고 휴지통을 읽어 남은 사진을 다시 확인받아야 한다")
    func lostResponse() async throws {
        let ids = unlocked.union(["photo-01"])
        try await base.trash(ids)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let form = PurgeForm(target: try await base.target(ids), editor: PhotoEditor(repository: repository))
        #expect(await form.purge() == false)
        #expect(form.errorMessage == "응답을 받지 못해 비우기가 시작됐는지 알 수 없어요. "
            + "고른 사진 4장 중 3장은 휴지통에서 나갔거나 이미 지워졌어요. 남은 1장을 다시 확인해 주세요")
        #expect(await form.purge() == false)
        #expect(await repository.editCalls.count == 1)
        form.confirmAgain()
        #expect(await form.purge())
        #expect(form.result?.failed == ["photo-01": .originalRemains])
    }

    @Test("요청이 닿지 못했을 때, 하나도 지워지지 않고 같은 장 수를 다시 확인해야 보낼 수 있어야 한다")
    func unreachableServer() async throws {
        try await base.trash(unlocked)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .fail : .normal })
        let form = PurgeForm(target: try await base.target(unlocked), editor: PhotoEditor(repository: repository))
        #expect(await form.purge() == false)
        #expect(form.errorMessage == "응답을 받지 못해 비우기가 시작됐는지 알 수 없어요. 사진을 다시 확인해 주세요")
        #expect(!form.isConfirming && form.target.photos.count == 3)
        #expect(try await base.trashedIds == unlocked)
        form.confirmAgain()
        #expect(await form.purge())
    }

    @Test("서버가 환경을 확인하지 못해 멈췄을 때, 사진이 그대로라고 알리고 다시 확인한 뒤 보낼 수 있어야 한다")
    func environmentUnverified() async throws {
        try await base.trash(unlocked)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .refuseUnverified : .normal })
        let form = PurgeForm(target: try await base.target(unlocked), editor: PhotoEditor(repository: repository))
        #expect(await form.purge() == false)
        #expect(form.alert == PurgeAlert(step: .failure, title: "비우지 않았어요", message: "서버 설정을 확인해야 해요. 사진은 그대로 있어요"))
        #expect(try await base.trashedIds == unlocked)
        #expect(form.canConfirmAgain)
        form.confirmAgain()
        #expect(await form.purge())
        #expect(form.alert?.step == .result)
    }

    @Test("서버가 환경이 아닌 다른 이유로 못 받았을 때, 예전 제목과 글을 그대로 보여야 한다")
    func otherFailuresKeepTheOldWording() async throws {
        try await base.trash(unlocked)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .fail : .normal })
        let form = PurgeForm(target: try await base.target(unlocked), editor: PhotoEditor(repository: repository))
        #expect(await form.purge() == false)
        #expect(form.alert?.title == "비우기")
        #expect(form.alert?.message == "응답을 받지 못해 비우기가 시작됐는지 알 수 없어요. 사진을 다시 확인해 주세요")
    }

    @Test("버린 것을 되돌릴 수 있는 동안 그중 일부를 비웠을 때, 이제 할 수 없는 되돌리기는 사라지고 다른 기록은 남아야 한다")
    func forgetsImpossibleUndo() async throws {
        let editor = PhotoEditor(repository: base)
        for ids in [unlocked, locked] {
            #expect(await BatchForm(
                target: BatchTarget(action: .trash, photos: library.photos.filter { ids.contains($0.id) }), editor: editor
            ).save())
        }
        #expect(await PurgeForm(target: try await base.target(["photo-55"]), editor: editor).purge())
        #expect(editor.batchChanges.map(\.count) == [2])
    }

    @Test("메모를 쓴 날의 사진을 모두 완전히 지웠을 때, 사진 메모만 함께 지워지고 하루 메모와 그 되돌리기는 남아야 한다")
    func purgeKeepsDayMemos() async throws {
        let editor = PhotoEditor(repository: base)
        let photo = try #require(library.photos.first { $0.id == "photo-55" })
        let date = Calendar.gmtDays.startOfDay(for: photo.localClock)
        let owner = AttachmentOwner.day(date.gmtDay)
        let ids = Set(PhotoDays(photos: try await base.allPhotos(), memos: []).day(date).photos.map(\.id))
        let dayMemos = try await editor.saveMemo(.add(owner, "생일 파티"), of: owner, changeId: "1")
        let photoMemos = library.memos.filter { $0.owner == .photo("photo-55") }
        #expect(dayMemos.count == 1 && photoMemos.count == 1)
        let dayMemoId = try #require(dayMemos.first?.id)
        let removedPhotoMemo = try await editor.saveMemo(.add(.photo("photo-55"), "지울 글"), of: .photo("photo-55"), changeId: "2")
            .first { !photoMemos.contains($0) }
        _ = try await editor.saveMemo(
            .remove(try #require(removedPhotoMemo?.id)), of: .photo("photo-55"), changeId: "3"
        )
        #expect(editor.lastRemoved(.memo, of: .photo("photo-55")) != nil)

        clock.advance(60 * 24 * 60 * 60)
        try await base.trash(ids)
        #expect(await PurgeForm(target: try await base.target(ids), editor: editor).purge())
        let expected = library.memos.filter { !photoMemos.contains($0) } + dayMemos
        #expect(try await base.memos() == expected)
        #expect(PhotoDays(photos: try await base.allPhotos(), memos: expected).day(date).photos.isEmpty)
        #expect(editor.lastRemoved(.memo, of: .photo("photo-55")) == nil)

        _ = try await editor.saveMemo(.remove(dayMemoId), of: owner, changeId: "4")
        #expect(try await base.memos() == library.memos.filter { !photoMemos.contains($0) })
        // 지운 뒤에 다른 사진을 비워도 하루 메모의 되돌리기는 남는다.
        try await base.trash(["photo-58"])
        #expect(await PurgeForm(target: try await base.target(["photo-58"]), editor: editor).purge())
        await editor.undo(try #require(editor.lastRemoved(.memo, of: owner)))
        #expect(try await base.memos() == expected && editor.lastRemoved(.memo, of: owner) == nil)
    }

    @Test("비웠는데 응답만 받지 못했을 때, 지워진 사진의 되돌리기만 사라지고 다른 곳에서 복구한 사진의 기록은 남아야 한다")
    func forgetsImpossibleUndoAfterLostResponse() async throws {
        let editor = PhotoEditor(repository: ScriptedRepository(base: base, editStep: { $0 == 3 ? .succeedThenFail : .normal }))
        for ids in [unlocked, locked] {
            #expect(await BatchForm(
                target: BatchTarget(action: .trash, photos: library.photos.filter { ids.contains($0.id) }), editor: editor
            ).save())
        }
        let restored = PurgeForm(target: try await base.target(["photo-01"]), editor: editor)
        try await base.restore(["photo-01"])
        #expect(await restored.purge() == false)
        #expect(editor.batchChanges.map(\.count) == [3, 2])

        #expect(await PurgeForm(target: try await base.target(["photo-55"]), editor: editor).purge() == false)
        #expect(try await base.trashedIds == ["photo-02", "photo-56", "photo-57"])
        #expect(editor.batchChanges.map(\.count) == [2])
    }

    @Test("날짜별 보기를 열어 둔 채 복구하거나 비웠을 때, 복구한 사진은 찍은 날에 바로 나오고 지운 사진은 나오지 않아야 한다", .timeLimit(.minutes(1)))
    func daysScreenFollowsTrash() async throws {
        clock.advance(60 * day)
        try await base.trash(locked)
        let editor = PhotoEditor(repository: base)
        let screen = try HostedScreen(DaysScreen(repository: base, editor: editor) { _, _ in })
        try await screen.find("2026.12.18 금, 사진 없음")
        let photos = library.photos.filter { locked.contains($0.id) }
        #expect(await BatchForm(target: BatchTarget(action: .restore, photos: photos), editor: editor).save())
        try await screen.find("2026.12.18 금, 사진 2장")

        #expect(await BatchForm(target: BatchTarget(action: .trash, photos: [photos[0]]), editor: editor).save())
        #expect(await PurgeForm(target: try await base.target(["photo-01"]), editor: editor).purge())
        try await screen.find("2026.12.18 금, 사진 1장")
        let reopened = try HostedScreen(DaysScreen(repository: base, editor: editor) { _, _ in })
        try await reopened.find("2026.12.18 금, 사진 1장")
    }
}

/// 휴지통 화면이 상태를 보여주고, 확인 없이 비우지 않는지.
@MainActor
struct TrashScreenTests {
    @Test("휴지통을 열었을 때, 남은 날이 보이고 알림창에서 확인해야만 비워지며 지우는 중인 사진은 모두 선택에서 빠져야 한다", .timeLimit(.minutes(1)))
    func selectsAndPurges() async throws {
        let base = MockPhotoRepository(library: try .load(), purgeWait: 0)
        try await base.trash(["photo-57", "photo-58", "photo-60"])
        await base.startPurging(["photo-60"])
        let repository = ScriptedRepository(base: base)
        let screen = try HostedScreen(TrashScreen(repository: repository, editor: PhotoEditor(repository: repository)), pushed: true)
        try await screen.find("30일 남음")
        try await screen.find("완전히 지우는 중, 복구할 수 없어요")
        try await screen.tap("선택")
        try await screen.find("선택 취소")
        try await screen.find("0장 선택")
        #expect(screen.element("고른 사진 복구")?.isEnabled == false)
        #expect(screen.element("고른 사진 비우기")?.isEnabled == false)
        try await screen.tap("모두 선택")
        #expect(screen.barElement("선택 취소") != nil)
        for label in ["모두 선택", "고른 사진 복구", "고른 사진 비우기"] {
            let frame = try await screen.find(label).accessibilityFrame
            #expect(frame.height.rounded() >= 44 && frame.width.rounded() >= 44, "\(label) \(frame)")
        }

        try await screen.tap("고른 사진 비우기")
        try await screen.find("사진 2장을 완전히 지울까요?")
        try await screen.find(PurgeAlert.waitNote)
        // 버튼을 누르기 전에도, 취소한 뒤에도 아무것도 보내지 않는다.
        #expect(await repository.editCalls.count == 0)
        try await screen.cancelDialog()
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
        #expect(await repository.editCalls.count == 0)
        #expect(try await base.trashedIds.count == 3)
        #expect(screen.exists("고른 사진 비우기"))

        try await screen.tap("고른 사진 비우기")
        try await screen.tap("완전히 지우기")
        try await screen.find("사진 2장을 완전히 지웠어요")
        #expect(await repository.editCalls.count == 1)
        try await screen.tap("확인")
        try await waitUntil { !screen.exists("30일 남음") }
        #expect(screen.exists("완전히 지우는 중, 복구할 수 없어요"))
        #expect(try await base.trashedIds == ["photo-60"])
    }

    @Test("묻는 사이에 한 장을 복구했을 때, 지우지 않고 알리며 다시 확인을 누르면 남은 장 수로 다시 물어야 한다", .timeLimit(.minutes(1)))
    func changedTargetAsksAgain() async throws {
        let base = MockPhotoRepository(library: try .load(), purgeWait: 0)
        try await base.trash(["photo-57", "photo-58"])
        let repository = ScriptedRepository(base: base)
        let screen = try HostedScreen(TrashScreen(repository: repository, editor: PhotoEditor(repository: repository)), pushed: true)
        try await screen.find("30일 남음")
        try await screen.tap("선택")
        try await screen.tap("모두 선택")
        try await screen.tap("고른 사진 비우기")
        try await screen.find("사진 2장을 완전히 지울까요?")
        try await base.restore(["photo-57"])

        try await screen.tap("완전히 지우기")
        try await screen.find("고른 사진 2장 중 1장은 휴지통에서 나갔거나 이미 지워졌어요. 남은 1장을 다시 확인해 주세요")
        try await screen.tap("다시 확인")
        try await screen.find("사진 1장을 완전히 지울까요?")
        try await screen.cancelDialog()
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
        #expect(await repository.editCalls.count == 0)
        #expect(try await base.trashedIds == ["photo-58"])
    }

    @Test(
        "지우는 동안에는 뒤로 가기, 선택 취소, 사진, 선택 바를 막고, 응답이 오든 실패하든 끝나면 풀어야 한다",
        .timeLimit(.minutes(1)), arguments: [false, true]
    )
    func blocksLeavingWhilePurging(fails: Bool) async throws {
        let base = MockPhotoRepository(library: try .load(), purgeWait: 0)
        try await base.trash(["photo-57", "photo-58"])
        let repository = ScriptedRepository(base: base, editStep: { _ in fails ? .waitThenFail : .wait })
        let stack = TrashStack()
        let screen = try HostedScreen(PushedTrash(stack: stack, trash: TrashScreen(repository: repository, editor: PhotoEditor(repository: repository))))
        // 앱처럼 맨 처음 화면이 먼저 보여 SwipeBackEnabler가 쓸기를 맡은 뒤에 휴지통으로 들어간다.
        try await waitUntil { swipeBack(in: screen) != nil }
        stack.path = [0]
        try await screen.find("30일 남음")
        try await waitUntil { screen.barElement("폴더") != nil }
        #expect(swipeBack(in: screen) == true)
        try await screen.tap("선택")
        try await screen.tap("모두 선택")
        #expect(gestures(on: screen) == [true, true])
        try await screen.tap("고른 사진 비우기")
        try await screen.tap("완전히 지우기")
        await repository.editGate.waitForCalls(1)

        try await waitUntil { screen.barElement("폴더") == nil }
        #expect(swipeBack(in: screen) == false)
        let cells = screen.elements.filter(\.isSelected)
        #expect(cells.count == 2 && cells.allSatisfy { !$0.isEnabled })
        // 꾹 누르기와 끌어 고르기는 스크롤 뷰에 달려 있어 그리드의 `.disabled`가 닿지 않는다.
        #expect(gestures(on: screen) == [false, false])
        for label in ["선택 취소", "모두 선택", "고른 사진 복구", "지우는 중"] {
            #expect(screen.element(label)?.isEnabled == false, "\(label)")
        }

        await repository.editGate.open(1)
        try await screen.find(fails ? "비우기" : "모두 지웠어요")
        try await waitUntil { screen.barElement("폴더") != nil }
        #expect(swipeBack(in: screen) == true)
        if fails {
            for label in ["선택 취소", "고른 사진 비우기"] {
                #expect(screen.element(label)?.isEnabled == true, "\(label)")
            }
            let lockedCells = screen.elements.filter { $0.isSelected && !$0.isEnabled }
            #expect(lockedCells.isEmpty)
            try await waitUntil { gestures(on: screen) == [true, true] }
        } else if gestures(on: screen) != nil {
            // 모두 지워 그리드가 없으면 인식기도 없다. 남아 있으면 고르기를 끝냈으니 꾹 누르기만 켜져 있다.
            try await waitUntil { gestures(on: screen) == [true, false] }
        }
    }

    /// 그리드의 꾹 누르기와 끌어 고르기가 켜져 있는지. 그리드가 없으면 nil이다.
    /// 테스트의 `NSObject.isEnabled`와 이름이 겹쳐 KVC로 읽는다.
    private func gestures(on screen: HostedScreen) -> [Bool]? {
        screen.window.descendant(SelectGestureArea.Area.self).map { area in
            [area.press, area.pan].map { $0.value(forKey: "enabled") as? Bool == true }
        }
    }

    @Test("비운 뒤 목록을 다시 읽지 못했을 때, 예전 목록일 수 있다고 알리고 다시 시도하면 지운 사진이 사라져야 한다", .timeLimit(.minutes(1)))
    func failedReloadIsShown() async throws {
        let base = MockPhotoRepository(library: try .load(), purgeWait: 0)
        try await base.trash(["photo-57"])
        // 1은 화면을 열 때, 2는 비우기 직전, 3은 비운 뒤다.
        let repository = ScriptedRepository(base: base, trashStep: { $0 == 3 ? .fail : .normal })
        let screen = try HostedScreen(TrashScreen(repository: repository, editor: PhotoEditor(repository: repository)), pushed: true)
        try await screen.find("30일 남음")
        try await screen.tap("선택")
        try await screen.find("선택 취소")
        try await screen.tap("모두 선택")
        try await screen.tap("고른 사진 비우기")
        try await screen.tap("완전히 지우기")
        try await screen.tap("확인")
        let notice = "휴지통을 다시 불러오지 못해서, 이미 복구했거나 지운 사진이 보일 수 있어요"
        try await screen.find(notice)
        #expect(screen.exists("30일 남음"))
        try await screen.tap("다시 시도")
        try await screen.find("휴지통이 비어 있어요")
        #expect(!screen.exists(notice))
    }
}

/// 앞 화면에서 밀어 넣은 휴지통. 시스템 뒤로 버튼("폴더")이 생긴다.
private struct PushedTrash: View {
    @Bindable var stack: TrashStack
    let trash: TrashScreen

    var body: some View {
        NavigationStack(path: $stack.path) {
            Text("폴더 홈")
                .navigationTitle("폴더")
                .background(SwipeBackEnabler())
                .navigationDestination(for: Int.self) { _ in trash }
        }
    }
}

@MainActor @Observable
private final class TrashStack {
    var path: [Int] = []
}

/// 왼쪽 끝에서 쓸어 돌아가기를 지금 시작할 수 있는지. 앱의 맨 처음 화면처럼 `SwipeBackEnabler`가 쓸기를 맡고 있지 않으면 nil이다.
@MainActor
private func swipeBack(in screen: HostedScreen) -> Bool? {
    let navigation = screen.window.descendants(UINavigationBar.self).lazy.compactMap { $0.delegate as? UINavigationController }.first
    guard let gesture = navigation?.interactivePopGestureRecognizer,
          let enabler = gesture.delegate as? SwipeBackEnabler.Controller else { return nil }
    return enabler.gestureRecognizerShouldBegin(gesture)
}
