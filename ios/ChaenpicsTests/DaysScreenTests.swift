import Foundation
import Testing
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
        #expect(screen.element("다음 달")?.isEnabled == false)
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
