import Foundation
import SwiftUI
import Testing
@testable import Chaenpics

/// 사진 화면과 고르기 막대의 "날짜별에서 보기". 날짜별 탭이 그날로 가서 그 사진을 보여 주고, 떠난 탭은 그대로 남는다.
@MainActor
struct ShowInDaysTests {
    private let library: MockLibrary

    init() throws {
        library = try .load()
    }

    // MARK: - 값

    @Test("날짜를 바꾼 사진일 때, 바꾼 날로 가야 하고 목록에 없는 사진은 갈 날이 없어야 한다")
    func dayOfPhoto() throws {
        let days = PhotoDays(photos: library.photos, memos: library.memos)

        #expect(days.date(of: "photo-40") == (try gmtDay("2026-10-02")))
        #expect(days.date(of: "photo-28") == (try gmtDay("2026-10-01")))
        #expect(days.date(of: "photo-none") == nil)
    }

    @Test("달력 보기에서 왔을 때, 앞뒤 날과 견줄 수 있게 월로 바뀌고 다른 보기는 그대로여야 한다")
    func revealingMode() {
        #expect(DaysScreen.Mode.calendar.revealing == .month)
        #expect(DaysScreen.Mode.year.revealing == .year)
        #expect(DaysScreen.Mode.month.revealing == .month)
        #expect(DaysScreen.Mode.week.revealing == .week)
    }

    @Test("그 사진이 든 칸을 찾을 때, 몇째 날의 몇째 칸인지 나와야 한다")
    func positionInSections() throws {
        let days = PhotoDays(photos: library.photos, memos: library.memos)
        let sections = days.sections(in: DayPeriod(.month, containing: try gmtDay("2026-10-01")))
        let position = try #require(sections.position(of: "photo-28"))

        #expect(sections[position.section].cells[position.cell].photo.id == "photo-28")
        #expect(position.section == sections.count - 1, "10월의 첫날이라 최근 날이 먼저인 그리드의 마지막 날이다")
        #expect(sections.position(of: "photo-01") == nil)
    }

    @Test("칸의 자리로 스크롤 비율을 구할 때, 그 칸의 가운데가 보이는 영역의 가운데에 와야 한다", arguments: [
        // 칸의 가운데, 날짜 높이, 보이는 높이
        (60.0, 300.0, 800.0),
        (900.0, 1_200.0, 700.0),
        (10.0, 20.0, 600.0),
    ])
    func centeringAnchor(cellMidY: Double, sectionHeight: Double, viewportHeight: Double) {
        let anchor = GridReveal.anchor(cellMidY: cellMidY, sectionHeight: sectionHeight, viewportHeight: viewportHeight)
        // scrollTo는 날짜의 `anchor.y` 자리를 보이는 영역의 `anchor.y` 자리에 둔다.
        let sectionTop = anchor.y * viewportHeight - anchor.y * sectionHeight
        #expect(abs(sectionTop + cellMidY - viewportHeight / 2) < 0.001)
    }

    // MARK: - 화면

    @Test("다른 탭에서 10월 첫날의 사진을 보러 왔을 때, 월 보기로 그 달이 나오고 그 사진이 화면 안에 보여야 한다", .timeLimit(.minutes(1)))
    func scrollsToPhoto() async throws {
        let repository = MockPhotoRepository(library: library)
        let screen = try HostedScreen(DaysScreen(
            placement: .tab, reveal: DaysReveal(photoId: "photo-28"), repository: repository, editor: PhotoEditor(repository: repository)
        ) { _, _ in }, pushed: true)

        try await screen.find("2026.10")
        #expect(screen.element("월")?.isSelected == true)
        // 10월은 27장이라 세 칸 그리드가 한 화면보다 길다. 첫날은 맨 아래라 스크롤해야 보인다.
        let bounds = screen.window.bounds
        try await waitUntil {
            screen.elements.contains { element in
                guard element.accessibilityLabel?.hasPrefix("사진, 2026.10.01") == true else { return false }
                let frame = element.accessibilityFrame
                return frame.minY >= bounds.minY && frame.maxY <= bounds.maxY
            }
        }
    }

    @Test("사진 정보에서 날짜별에서 보기를 눌렀을 때, 보고 있던 사진을 날짜별로 넘겨야 한다", .timeLimit(.minutes(1)))
    func fromPhotoScreen() async throws {
        let repository = MockPhotoRepository(library: library)
        let shown = Shown()
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-01", photoIds: ["photo-01"], origin: "받은 편지함", repository: repository,
            editor: PhotoEditor(repository: repository), showsInfo: true
        ).environment(\.showInDays) { shown.ids.append($0) }, pushed: true)

        try await screen.tap("날짜별에서 보기")
        #expect(shown.ids == ["photo-01"])
    }

    @Test("날짜별 탭 안에서 사진 정보를 열었을 때, 날짜별에서 보기가 없어야 한다", .timeLimit(.minutes(1)))
    func noButtonInsideDays() async throws {
        let repository = MockPhotoRepository(library: library)
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-01", photoIds: ["photo-01"], origin: "날짜별", repository: repository,
            editor: PhotoEditor(repository: repository), showsInfo: true
        ), pushed: true)

        try await screen.find("날짜 바꾸기")
        #expect(!screen.exists("날짜별에서 보기"))
    }

    @Test("고르는 중에 날짜별에서 보기를 눌렀을 때, 날짜별 탭의 그 달로 가고 돌아오면 고른 것이 그대로여야 한다", .timeLimit(.minutes(1)))
    func fromSelectionBar() async throws {
        let screen = try HostedScreen(RootView(repository: MockPhotoRepository(library: library)))
        try await screen.tap("받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요")
        try await waitUntil { screen.barElement("선택") != nil }
        try await screen.tap("선택")
        try await waitUntil { screen.barElement("선택 취소") != nil }
        try await screen.tap("사진, 2026.12.18 · 서울")
        try await waitUntil { screen.elements.contains { $0.accessibilityLabel?.hasPrefix("1장 선택 · ") == true } }
        try await screen.tap("날짜별에서 보기")

        try await screen.find("2026.12")
        try await waitUntil { screen.element("월")?.isSelected == true }
        // 날짜별 탭에서는 고르는 중이 아니라 탭 막대가 보인다.
        try await screen.find("인물")

        try await screen.tap("폴더")
        try await waitUntil { screen.elements.contains { $0.accessibilityLabel?.hasPrefix("1장 선택 · ") == true } }
        // 고르는 중이라 탭 막대가 다시 숨는다. 날짜별 탭이 늦게 사라지며 고르는 중을 끄면 탭 막대가 선택 막대를 가린다.
        try await waitUntil { !screen.exists("인물") }
    }
}

private final class Shown: @unchecked Sendable {
    var ids: [Photo.ID] = []
}
