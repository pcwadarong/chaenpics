import Foundation
import Testing
import UIKit
@testable import Chaenpics

/// 사진 화면에서 여는 날짜 시트(한 장, 롤)와 시간 밀기 사이를 오가는 흐름. 저장은 사진 화면처럼 편집기로 보낸다.
@MainActor
struct DateSheetTests {
    private let library: MockLibrary
    private let base: MockPhotoRepository
    private let editor: PhotoEditor
    private let photo: Photo

    init() throws {
        library = try .load()
        base = MockPhotoRepository(library: library)
        editor = PhotoEditor(repository: base)
        photo = try #require(library.photos.first { $0.id == "photo-40" })
    }

    private func shift(_ minutes: Int, _ confirmed: TimeShiftTarget) async throws {
        try await editor.shiftTime(of: confirmed, byMinutes: minutes)
    }

    private func pick(_ day: String, on screen: HostedScreen) async throws {
        try await waitUntil { screen.window.descendant(UIDatePicker.self) != nil }
        let picker = try #require(screen.window.descendant(UIDatePicker.self))
        picker.date = try Date("\(day)T12:00:00Z", strategy: .iso8601)
        picker.sendActions(for: .valueChanged)
    }

    private func pickedDay(on screen: HostedScreen) async throws -> String {
        try await waitUntil { screen.window.descendant(UIDatePicker.self) != nil }
        return try #require(screen.window.descendant(UIDatePicker.self)).date.gmtDay
    }

    private func pickHours(_ row: Int, on screen: HostedScreen) async throws {
        try await waitUntil { screen.window.descendant(UIPickerView.self) != nil }
        let wheel = try #require(screen.window.descendant(UIPickerView.self))
        wheel.selectRow(row, inComponent: 0, animated: false)
        wheel.delegate?.pickerView?(wheel, didSelectRow: row, inComponent: 0)
    }

    private func savedDay(of id: Photo.ID) async throws -> String {
        let saved = try await base.photo(id: id)
        return saved.localClock.gmtDay
    }

    @Test("한 장의 날짜를 고르고 시간 밀기에 다녀왔을 때, 고른 날짜가 남아 있고 저장하기 전에는 사진이 그대로여야 한다", .timeLimit(.minutes(1)))
    func takenDateKeepsDay() async throws {
        let before = try await base.allPhotos()
        let screen = try HostedScreen(
            DateSheet(
                dayTitle: "날짜 바꾸기", dayForm: TakenDateForm(photo: photo),
                target: TimeShiftTarget(photo: photo, photos: [photo]), shift: shift
            ) { form, showShift in
                TakenDateSheet(photo: photo, form: form, showShift: showShift, repository: base) { [editor, photo] in
                    try await editor.save(PhotoEdits(takenAtOverride: $0), for: [photo.id], confirmedCount: 1)
                }
            }
        )
        try await pick("2026-10-05", on: screen)
        try await waitUntil { screen.element("이 날짜로 바꾸기")?.isEnabled == true }

        try await screen.tap("시간 밀기")
        try await pickHours(2, on: screen)
        try await screen.tap("날짜 바꾸기로 돌아가기")
        #expect(try await pickedDay(on: screen) == "2026-10-05")
        #expect(try await base.allPhotos() == before)

        // 다시 넘어가도 밀 시간이 남아 있다. 고른 사진의 날짜 시트와 같다.
        try await screen.tap("시간 밀기")
        try await waitUntil { screen.element("이만큼 밀기")?.isEnabled == true }
        try await screen.tap("날짜 바꾸기로 돌아가기")
        #expect(try await base.allPhotos() == before)

        try await screen.tap("이 날짜로 바꾸기")
        try await waitUntil { (try? await savedDay(of: photo.id)) == "2026-10-05" }
    }

    @Test("롤의 시간을 장 수 확인까지 골랐다가 날짜로 돌아왔을 때, 고른 날짜가 남고 다시 넘어가면 시간을 고르는 데서 시작하며 저장하기 전에는 사진이 그대로여야 한다", .timeLimit(.minutes(1)))
    func rollDateKeepsDay() async throws {
        let roll = try #require(FilmRoll.grouped(library.photos).first { $0.photoIds == rollIds })
        let before = try await base.allPhotos()
        let screen = try HostedScreen(
            DateSheet(
                dayTitle: "롤 날짜 바꾸기", dayForm: RollDateForm(photo: photo, roll: roll),
                target: TimeShiftTarget(photo: photo, roll: roll), shift: shift
            ) { form, showShift in
                RollDateSheet(form: form, showShift: showShift) { [editor, photo] day, confirmed in
                    try await editor.moveRoll(of: photo.id, to: day, confirmed: confirmed)
                }
            }
        )
        try await pick("2026-10-05", on: screen)
        try await waitUntil { screen.element("이 날짜로 바꾸기")?.isEnabled == true }

        try await screen.tap("시간 밀기")
        try await pickHours(9, on: screen)
        try await waitUntil { screen.element("이만큼 밀기")?.isEnabled == true }
        try await screen.tap("이만큼 밀기")
        try await screen.find("7장 모두 밀기")
        try await screen.tap("롤 날짜 바꾸기로 돌아가기")
        #expect(try await pickedDay(on: screen) == "2026-10-05")
        #expect(try await base.allPhotos() == before)

        try await screen.tap("시간 밀기")
        try await waitUntil { screen.element("이만큼 밀기")?.isEnabled == true }
        #expect(!screen.exists("7장 모두 밀기"))
        try await screen.tap("롤 날짜 바꾸기로 돌아가기")
        #expect(try await base.allPhotos() == before)

        try await screen.tap("이 날짜로 바꾸기")
        try await screen.tap("7장 모두 바꾸기")
        for id in rollIds {
            try await waitUntil { (try? await savedDay(of: id)) == "2026-10-05" }
        }
    }

    private func scanSheet(_ id: Photo.ID, ledger: AnalysisLedger? = nil) throws -> (HostedScreen, TakenDateForm) {
        let scan = try #require(library.photos.first { $0.id == id })
        let form = TakenDateForm(photo: scan)
        let sheet = TakenDateSheet(photo: scan, form: form, showShift: {}, repository: base) { [editor] in
            try await editor.save(PhotoEdits(takenAtOverride: $0), for: [scan.id], confirmedCount: 1)
        }
        return (try HostedScreen(sheet.environment(\.analysisLedger, ledger)), form)
    }

    @Test("날짜를 짐작한 필름 스캔의 시트일 때, 같은 사람이 나온 확실한 사진의 날을 추천하고 누르면 달력만 그 날로 바뀌어야 한다", .timeLimit(.minutes(1)))
    func suggestsDayForGuessedScan() async throws {
        // photo-60은 날짜를 고치지 않은 필름 스캔이고, 지민은 휴대폰 사진 photo-24(2026.11.15)에만 나온다.
        let (screen, form) = try scanSheet("photo-60")
        try await screen.find("이때쯤인가요?")
        // 근거 사진 칸("… 사진 크게 보기")과 달력을 채우는 줄이 따로 눌린다.
        let isRow = { (label: String?) in label?.hasPrefix("2026.11.15") == true && label?.hasSuffix("크게 보기") == false }
        try await waitUntil { screen.elements.contains { isRow($0.accessibilityLabel) } }
        #expect(screen.exists("2026.11.15 일 사진 크게 보기"))
        let row = try #require(screen.elements.first { isRow($0.accessibilityLabel) }?.accessibilityLabel)
        #expect(row.contains("같은 사람"), "\(row)")
        #expect(try #require(screen.element("이 날짜로 바꾸기")).isEnabled == false)
        try await screen.tap(row)
        #expect(form.day.gmtDay == (try Date("2026-11-15T00:00:00Z", strategy: .iso8601)).gmtDay)
        try await waitUntil { screen.element("이 날짜로 바꾸기")?.isEnabled == true }
        // 저장은 하지 않는다.
        #expect(try await base.photo(id: "photo-60").takenAtOverride == nil)
    }

    @Test("사람도 위치도 없는 필름 스캔의 시트일 때, 장부의 벡터가 닮은 사진의 날을 닮은 장면으로 추천해야 한다", .timeLimit(.minutes(1)))
    func suggestsDayFromSceneAlone() async throws {
        // photo-59는 사람과 위치가 없는 필름 스캔이다. 장부에 photo-58(2026.04.05)과 같은 벡터를 적는다.
        let file = FileManager.default.temporaryDirectory.appending(path: "date-sheet-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        let ledger = AnalysisLedger(file: file)
        var random = SeededRandom(seed: 9)
        let vector = FeaturePrintAnalyzer.encode(random.unitVector())
        try await ledger.record(
            ["photo-59", "photo-58"].map { (photoId: $0, result: vector) }, step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version
        )
        let (screen, form) = try scanSheet("photo-59", ledger: ledger)
        try await screen.find("이때쯤인가요?")
        let isRow = { (label: String?) in label?.hasPrefix("2026.04.05") == true && label?.hasSuffix("크게 보기") == false }
        try await waitUntil { screen.elements.contains { isRow($0.accessibilityLabel) } }
        let row = try #require(screen.elements.first { isRow($0.accessibilityLabel) }?.accessibilityLabel)
        #expect(row.contains("닮은 장면"), "\(row)")
        try await screen.tap(row)
        #expect(form.day.gmtDay == (try Date("2026-04-05T00:00:00Z", strategy: .iso8601)).gmtDay)
    }

    @Test("근거가 없는 짐작한 사진과 날짜가 확실한 사진의 시트일 때, 추천 칸이 없어야 한다", .timeLimit(.minutes(1)))
    func hidesSuggestionsWithoutEvidence() async throws {
        for id in ["photo-59", "photo-24"] {
            let (screen, _) = try scanSheet(id)
            try await screen.find("이 날짜로 바꾸기")
            try await Task.sleep(for: .milliseconds(500))
            #expect(!screen.exists("이때쯤인가요?"), "\(id)")
        }
    }
}
