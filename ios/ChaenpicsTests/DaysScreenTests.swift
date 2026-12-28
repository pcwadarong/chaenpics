import Foundation
import Testing
import UIKit
@testable import Chaenpics

/// 날짜별 보기가 고른 보기와 날짜에 따라 무엇을 보여주는지.
@MainActor
struct DaysScreenTests {
    private func screen(_ library: MockLibrary, open: @escaping (FolderRoute) -> Void = { _ in }) throws -> HostedScreen {
        let repository = MockPhotoRepository(library: library)
        return try HostedScreen(DaysScreen(repository: repository, editor: PhotoEditor(repository: repository), open: open))
    }

    @Test("날짜별에 들어갔을 때, 마지막으로 찍은 달이 나오고 날짜를 누르면 그날의 사진과 메모가 보여야 한다", .timeLimit(.minutes(1)))
    func calendarShowsDay() async throws {
        var opened: [FolderRoute] = []
        let screen = try screen(.load()) { opened.append($0) }
        try await screen.find("2026.12")
        #expect(screen.element("달력")?.isSelected == true)
        #expect(screen.element("2026.12.18 금, 사진 2장")?.isSelected == true)
        try await screen.tap("월")
        // iOS 세그먼트는 고른 값을 다음 그리기에 넘겨, 달력의 "다음 달"이 잠깐 남아 있다.
        try await waitUntil { screen.element("다음 달")?.isEnabled == false }
        try await screen.tap("달력")
        try await screen.tap("이전 달")
        try await screen.tap("이전 달")
        try await screen.tap("2026.10.02 금, 사진 12장, 메모 있음")
        try await screen.find("10.02 금 · 애월 · 협재")
        try await screen.find("제주 첫날. 바람이 많이 불었지만 바다는 맑았다.")
        for label in ["연", "이전 달", "2026.10.05 월, 사진 없음", "사진 7장 더 보기"] {
            let frame = try await screen.find(label).accessibilityFrame
            #expect(frame.height.rounded() >= 44 && frame.width.rounded() >= 44, "\(label) \(frame)")
        }

        try await screen.tap("사진, 2026.10.02 · 애월")
        guard case .photo("photo-39", let photoIds, "날짜별") = opened.first else {
            Issue.record("\(opened)")
            return
        }
        #expect(photoIds.count == 12)

        try await screen.tap("2026.10.05 월, 사진 없음")
        try await screen.find("이날 찍은 사진이 없어요")
        #expect(!screen.exists("제주 첫날. 바람이 많이 불었지만 바다는 맑았다."))
    }

    @Test("보기를 바꿨을 때, 고른 날이 든 주, 달, 해의 사진만 보여야 한다", .timeLimit(.minutes(1)))
    func modesKeepDay() async throws {
        let screen = try screen(.load())
        try await screen.tap("이전 달")
        try await screen.tap("이전 달")
        try await screen.tap("2026.10.02 금, 사진 12장, 메모 있음")
        try await screen.tap("주")
        try await screen.find("2026.09.27 ~ 10.03")
        try await screen.find("2026.10.03 토, 애월 · 서귀포")
        try await screen.tap("다음 주")
        try await screen.find("2026.10.04 일, 서귀포")
        try await screen.tap("다음 주")
        try await screen.find("이 주에 찍은 사진이 없어요")
        try await screen.tap("월")
        try await screen.find("2026.10")
        try await screen.tap("연")
        try await screen.find("2026.12 · 13장")
        #expect(screen.element("이전 해")?.isEnabled == false)
    }

    private func labels(in screen: HostedScreen) -> [String] { screen.elements.compactMap(\.accessibilityLabel) }

    @Test("날짜별에서 사진을 고를 때, 폴더와 같은 선택 막대가 나오고 기간이나 보기를 바꾸면 안 보이는 사진은 빠져야 한다", .timeLimit(.minutes(1)))
    func selectsAndDropsHiddenPhotos() async throws {
        let repository = MockPhotoRepository(library: try .load())
        // 머리의 "선택"은 내비게이션 막대에 있어 밀어 넣은 화면으로 띄운다.
        let screen = try HostedScreen(
            DaysScreen(repository: repository, editor: PhotoEditor(repository: repository)) { _ in }, pushed: true
        )
        // 달력: 고른 날의 사진을 고른다.
        try await screen.find("2026.12.18 금, 사진 2장")
        try await screen.tap("선택")
        try await screen.tap("사진, 2026.12.18")
        try await waitUntil { labels(in: screen).contains { $0.hasPrefix("1장 선택 · ") } }
        for label in ["고른 사진 이동", "고른 사진 태그", "고른 사진 날짜와 시간", "고른 사진 내보내기", "고른 사진 삭제"] {
            #expect(screen.element(label)?.isEnabled == true, "\(label)")
        }
        #expect(screen.element("고른 사진 묶기") == nil, "날짜별에는 비슷한 사진 묶음이 없다")
        // 다른 날을 누르면 보던 날의 사진이 안 보여 빠진다.
        let otherDay = try #require(screen.elements.first { $0.accessibilityLabel?.hasPrefix("2026.12.14 ") == true })
        #expect(otherDay.activate())
        try await screen.find("0장 선택")

        // 월 보기: 고른 뒤 이전 달로 가면 빠진다.
        try await screen.tap("월")
        try await screen.tap("사진, 2026.12.18")
        try await waitUntil { labels(in: screen).contains { $0.hasPrefix("1장 선택 · ") } }
        try await screen.tap("이전 달")
        try await screen.find("0장 선택")
        try await screen.tap("선택 취소")
        try await waitUntil { screen.exists("선택") }
    }

    @Test("보는 중에 사진의 날짜를 바꿨을 때, 보던 날에 머문 채 사진만 바꾼 날로 옮겨가야 한다", .timeLimit(.minutes(1)))
    func movesEditedPhoto() async throws {
        let library = try MockLibrary.load()
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(DaysScreen(repository: repository, editor: editor) { _ in })
        try await screen.find("2026.12.18 금, 사진 2장")
        for photo in library.photos where ["photo-01", "photo-02"].contains(photo.id) {
            try await editor.save(PhotoEdits(takenAtOverride: photo.takenAtMoved(to: gmtDay("2026-12-01"))), for: photo.id)
        }
        try await screen.find("2026.12.01 화, 사진 2장")
        #expect(screen.element("2026.12.18 금, 사진 없음")?.isSelected == true)
    }

    @Test("사진이 없는 날에 메모를 쓰는 동안 뒤의 달력이 다른 날과 달로 넘어가도, 처음 고른 날에만 저장되고 바로 보여야 한다", .timeLimit(.minutes(1)))
    func savesToFirstDay() async throws {
        let library = try MockLibrary.load()
        let repository = MockPhotoRepository(library: library)
        let screen = try HostedScreen(
            DaysScreen(date: gmtDay("2026-10-05"), repository: repository, editor: PhotoEditor(repository: repository)) { _ in }
        )
        #expect(try await screen.find("2026.10.05 월, 사진 없음").isSelected)
        let otherDay = try await screen.find("2026.10.02 금, 사진 12장, 메모 있음")
        let nextMonth = try await screen.find("다음 달")
        try await screen.tap("메모 추가")
        try await waitUntil { screen.window.descendant(UITextView.self) != nil }
        let field = try #require(screen.window.descendant(UITextView.self))
        field.insertText("쉬는 날")
        try await waitUntil { screen.element("저장")?.isEnabled == true }
        #expect(otherDay.accessibilityActivate())
        try await screen.find("10.02 금 · 애월 · 협재")
        #expect(nextMonth.accessibilityActivate())
        try await screen.find("2026.11")
        #expect(screen.window.descendant(UITextView.self)?.text == "쉬는 날")
        #expect(screen.exists("2026.10.05 월"))
        #expect(screen.element("저장")?.isEnabled == true)
        try await screen.tap("저장")
        try await waitUntil { screen.window.descendant(UITextView.self) == nil }

        let added = try await repository.memos().filter { !library.memos.contains($0) }
        #expect(added.map(\.body) == ["쉬는 날"] && added.map(\.owner) == [.day("2026-10-05")])
        #expect(try await repository.memos().count == library.memos.count + 1)
        try await screen.tap("이전 달")
        try await screen.tap("2026.10.05 월, 사진 없음, 메모 있음")
        try await screen.tap("쉬는 날")
        try await screen.tap("메모 지우기")
        try await screen.find("메모를 지웠어요")
        try await screen.find("2026.10.05 월, 사진 없음")
        try await screen.tap("2026.10.02 금, 사진 12장, 메모 있음")
        try await waitUntil { !screen.exists("메모를 지웠어요") }
        #expect(try await repository.memos() == library.memos)
    }

    @Test("사진이 끝난 달 뒤에서도, 달력은 넘어가서 메모를 쓸 수 있어야 한다", .timeLimit(.minutes(1)))
    func calendarPassesLastPhoto() async throws {
        let screen = try screen(.load())
        try await screen.tap("다음 달")
        try await screen.find("2027.01")
        #expect(try await screen.find("2027.01.01 금, 사진 없음").isSelected)
        #expect(try await screen.find("메모 추가").isEnabled)
        try await screen.tap("월")
        try await screen.find("이 달에 찍은 사진이 없어요")
        #expect(screen.element("이전 달")?.isEnabled == true && screen.element("다음 달")?.isEnabled == false)
    }

    @Test("메모 모아보기에서 하루 메모를 눌렀을 때, 사진 화면이 아니라 그날이 열려야 한다", .timeLimit(.minutes(1)))
    func memosOpenDay() async throws {
        var opened: [FolderRoute] = []
        let repository = MockPhotoRepository(library: try .load())
        let screen = try HostedScreen(MemosScreen(repository: repository, editor: PhotoEditor(repository: repository)) { opened.append($0) })
        try await screen.find("3장 · 하루 1개")
        try await screen.tap("그날 메모 · 2026.10.02, 제주 첫날. 바람이 많이 불었지만 바다는 맑았다.")
        #expect(opened == [.day(try gmtDay("2026-10-02"))])
    }

    @Test("사진도 메모도 없을 때, 달력 대신 아직 사진이 없다고 알려야 한다", .timeLimit(.minutes(1)))
    func emptyLibrary() async throws {
        var library = try MockLibrary.load()
        library.photos = []
        library.memos = []
        let screen = try screen(library)
        try await screen.find("아직 사진이 없어요")
        #expect(!screen.exists("달력"))
    }
}
