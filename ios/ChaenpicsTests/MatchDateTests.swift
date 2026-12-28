import Foundation
import Testing
@testable import Chaenpics

/// 고른 사진을 기준 사진의 날로 맞추기. 기준 사진을 누른 날로 확인하고, 확인한 장 수만큼만 바뀌어야 한다. 화면은 그리지 않는다.
/// 날짜가 걸려 있어 `TEST_RUNNER_TZ=UTC`로도 돌린다.
@MainActor
struct MatchDateTests {
    private let library: MockLibrary
    private let base: MockPhotoRepository

    init() throws {
        library = try .load()
        base = MockPhotoRepository(library: library)
    }

    private func photos(_ ids: [Photo.ID], from all: [Photo]? = nil) -> [Photo] {
        let all = all ?? library.photos
        return ids.compactMap { id in all.first { $0.id == id } }
    }

    private func photo(_ id: Photo.ID) throws -> Photo { try #require(library.photos.first { $0.id == id }) }

    /// 기준 사진 그리드까지 들어간 폼.
    private func matchingForm(_ ids: [Photo.ID], editor: PhotoEditor) -> BatchDateForm {
        let form = BatchDateForm(photos: photos(ids), editor: editor)
        form.showMatching()
        return form
    }

    @Test("기준 사진 그리드로 들어갔을 때, 기준을 누르기 전에는 확인 막대가 없고 날짜로 돌아오면 달력의 날이 다시 확인 막대에 나와야 한다")
    func noBarUntilReferenceIsPicked() throws {
        let form = BatchDateForm(photos: photos(["photo-57", "photo-40"]), editor: PhotoEditor(repository: base))
        #expect(form.picker.batch != nil, "시트는 첫 사진의 날로 열린다")
        form.showMatching()
        #expect(form.isMatching && form.title == "기준 사진 고르기" && form.picker.batch == nil)
        form.showDay()
        #expect(!form.isMatching && form.title == "2장 날짜 바꾸기" && form.picker.batch != nil)
    }

    @Test("찍은 곳의 시차가 다른 사진을 기준으로 맞출 때, 기준 사진이 찍힌 곳의 날로 바뀌고 고른 사진은 각자 찍은 곳의 시각을 지켜야 한다")
    func keepsLocalDayAcrossTimeZones() async throws {
        let editor = PhotoEditor(repository: base)
        let before = try await base.allPhotos()
        // 44는 제주(+9)의 10.03 00:30이라 UTC로는 10.02다. 57은 +2의 05.14 22:15라 UTC로 날을 세면 하루 밀린다.
        let form = matchingForm(["photo-57", "photo-40"], editor: editor)
        form.match(to: try photo("photo-44"))
        #expect(form.referenceId == "photo-44" && form.day.gmtDay == "2026-10-03")
        #expect(form.picker.batch?.target.detail == "고른 사진 2장을 2026.10.03으로 바꿔요. 시각은 사진마다 그대로예요")
        #expect(form.picker.batch?.target.confirmTitle == "2장 날짜 바꾸기")
        #expect(await form.picker.startSaving()?.value == true)

        for (old, new) in zip(before, try await base.allPhotos()) {
            guard ["photo-57", "photo-40"].contains(old.id) else {
                #expect(new == old)
                continue
            }
            #expect(new.localDay(of: new.takenAt) == "2026-10-03")
            #expect(new.localClock.gmtClock == old.localClock.gmtClock && new.tzOffset == old.tzOffset)
            #expect(new.takenAtOriginal == old.takenAtOriginal, "원본 파일의 촬영 정보는 그대로다")
        }
        #expect(editor.batchChanges.last?.summary == "사진 2장을 2026.10.03으로 바꿨어요")
    }

    @Test("기준 사진이 고른 사진 가운데 하나일 때, 그 사진은 빼고 나머지만 세어 확인받고 확인한 사진만 바뀌어야 한다")
    func referenceAmongPicked() async throws {
        let editor = PhotoEditor(repository: base)
        let before = try await base.allPhotos()
        let form = matchingForm(["photo-39", "photo-40", "photo-44"], editor: editor)
        form.match(to: try photo("photo-44"))
        let batch = try #require(form.picker.batch)
        #expect(batch.target.changingIds == ["photo-39", "photo-40"])
        #expect(batch.target.detail == "고른 사진 3장 중 2장을 2026.10.03으로 바꿔요. 시각은 사진마다 그대로예요. 1장은 이미 그 날짜예요")
        #expect(batch.target.confirmTitle == "2장 날짜 바꾸기")
        #expect(await form.picker.startSaving()?.value == true)

        let changed = Set(zip(before, try await base.allPhotos()).filter { $0 != $1 }.map(\.0.id))
        #expect(changed == batch.target.changingIds && editor.batchChanges.last?.count == 2)
    }

    @Test("고른 사진이 모두 이미 기준 사진의 날일 때, 막대는 이미 그 날짜라고 알리고 확인 버튼이 없어야 한다")
    func alreadyOnReferenceDay() async throws {
        let editor = PhotoEditor(repository: base)
        let form = matchingForm(["photo-44", "photo-45"], editor: editor)
        form.match(to: try photo("photo-52"))
        #expect(form.picker.batch?.target.detail == "고른 사진 2장은 이미 2026.10.03에 찍은 사진이에요")
        #expect(form.picker.batch?.hasPhotosToChange == false)
        #expect(await form.picker.startSaving()?.value != true && editor.batchChanges.isEmpty)
    }

    @Test("기준을 고르는 동안 목록이 새로 와서 기준 사진의 날이 바뀌었을 때, 누른 순간의 날로 확인한 그대로 저장해야 한다")
    func keepsPickedDayWhenListReloads() async throws {
        let editor = PhotoEditor(repository: base)
        let days = Loader(editor: editor) { [base] in PhotoDays(photos: try await base.allPhotos(), memos: []) }
        await days.load()
        let form = matchingForm(["photo-57", "photo-40"], editor: editor)
        form.match(to: try #require(days.value?.photos.first { $0.id == "photo-44" }))
        let confirmed = try #require(form.picker.batch?.target)

        // 다른 기기가 기준 사진의 날짜를 하루 미루고, 그리드는 다시 읽는다.
        let reference = try await base.photo(id: "photo-44")
        _ = try await base.editPhotos(
            ["photo-44": PhotoEdits(takenAtOverride: reference.takenAtShifted(byMinutes: 24 * 60))], confirmedCount: nil
        )
        await days.load()
        #expect(days.value?.date(of: "photo-44") == (try gmtDay("2026-10-04")))
        #expect(form.picker.batch?.target == confirmed && form.day.gmtDay == "2026-10-03")

        #expect(await form.picker.startSaving()?.value == true)
        let saved = photos(["photo-57", "photo-40"], from: try await base.allPhotos())
        #expect(saved.allSatisfy { $0.localDay(of: $0.takenAt) == "2026-10-03" })
        #expect(editor.batchChanges.last?.count == confirmed.changingPhotos.count)
    }

    @Test("기준을 고르는 동안 고른 사진이 다른 기기에서 지워졌을 때, 아무것도 바꾸지 않고 새 장 수를 다시 확인받은 뒤 그 장 수만 바꿔야 한다")
    func pickedPhotoTrashedElsewhere() async throws {
        let editor = PhotoEditor(repository: base)
        let form = matchingForm(["photo-39", "photo-40", "photo-57"], editor: editor)
        _ = try await base.trashPhotos(["photo-40"], confirmedCount: nil, changeId: "other")
        form.match(to: try photo("photo-45"))
        #expect(form.picker.batch?.target.confirmTitle == "3장 날짜 바꾸기", "누를 때는 아직 모른다")
        let before = try await base.allPhotos()

        #expect(await form.picker.startSaving()?.value == false)
        #expect(form.picker.batch?.errorMessage == "고른 사진이 3장에서 2장으로 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요")
        #expect(try await base.allPhotos() == before && editor.batchChanges.isEmpty)
        #expect(form.picker.photos.map(\.id) == ["photo-39", "photo-57"] && form.picker.startSaving() == nil)

        form.picker.batch?.confirmAgain()
        #expect(form.picker.batch?.target.confirmTitle == "2장 날짜 바꾸기")
        #expect(await form.picker.startSaving()?.value == true)
        let changed = Set(zip(before, try await base.allPhotos()).filter { $0 != $1 }.map(\.0.id))
        #expect(changed == ["photo-39", "photo-57"] && editor.batchChanges.last?.count == 2)
    }

    @Test("시각 없이 자정으로 짐작한 사진을 기준 사진의 날로 옮길 때, 그날의 가장 이른 사진이 되어 날짜별에서는 기준 사진 뒤(그날의 맨 끝)에 놓여야 한다")
    func guessedMidnightGoesToStartOfDay() throws {
        var guessed = try photo("photo-28")
        // +9의 자정. 날만 알고 시각은 몰라 0시로 넣은 사진이다.
        guessed.takenAtOverride = try Date("2026-08-01T00:00:00+09:00", strategy: .iso8601)
        let reference = try photo("photo-45")
        guard case .set(let moved) = guessed.takenAtMoved(to: reference.localClock) else {
            Issue.record("파일의 시각과 같아질 수 없다")
            return
        }
        guessed.takenAtOverride = moved
        #expect(guessed.localTimeText(of: guessed.takenAt) == "2026.10.03 00:00")

        let days = PhotoDays(photos: library.photos.filter { $0.id != guessed.id } + [guessed], memos: [])
        let day = try #require(days.date(of: reference.id)).gmtDay
        let order = days.day(try gmtDay(day)).photos.map(\.id)
        #expect(order.last == guessed.id)
        #expect(try #require(order.firstIndex(of: reference.id)) < order.count - 1)
    }
}
