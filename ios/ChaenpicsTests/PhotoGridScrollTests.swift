import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

/// 날짜마다 장 수가 크게 다른 폴더를 끝까지 내릴 때 화면이 멈추지 않는지.
/// 멈추면 메인 스레드가 돌아오지 않아 시간 제한으로 실패한다.
@MainActor
struct PhotoGridScrollTests {
    private let library: MockLibrary

    init() throws { library = try .load() }

    /// 날짜마다 `days`의 장 수만큼 사진을 넣은 폴더를 띄운다. 넣은 사진은 폴더에 원래 있던 사진보다 새것이라 위에 온다.
    /// 장소 이름은 "[날짜-순서]"다.
    private func folder(
        _ id: Folder.ID = "folder-inbox", days: [Int], keepingOthers: Bool = false
    ) async throws -> (screen: HostedScreen, scroll: UIScrollView, editor: PhotoEditor, repository: MockPhotoRepository) {
        var library = library
        let template = try #require(library.photos.first { $0.id == "photo-01" })
        let added = try days.enumerated().flatMap { day, count in
            try (0..<count).map { order in
                let takenAt = template.takenAtOriginal.addingTimeInterval(Double(200 * 86_400 - day * 86_400 - order * 60))
                let values: [String: Any?] = [
                    "folderId": id,
                    "placeName": "[\(day)-\(order)]",
                    "favorite": false,
                    "takenAtOriginal": takenAt.timeIntervalSinceReferenceDate,
                ]
                return try template.changing(id: "day\(day)-\(order)", values)
            }
        }
        library.photos = (keepingOthers ? library.photos : []) + added
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(FolderScreen(
            folder: try #require(library.folders.first { $0.id == id }), parents: [], repository: repository,
            editor: editor, open: { _ in }
        ))
        try await waitUntil { screen.element("선택")?.isEnabled == true }
        try await waitUntil { screen.window.descendant(DragSelectArea.Area.self)?.pan.view != nil }
        let area = try #require(screen.window.descendant(DragSelectArea.Area.self))
        return (screen, try #require(area.pan.view as? UIScrollView), editor, repository)
    }

    /// 손가락을 놓은 뒤처럼 점점 느려지며 끝까지 내렸다가 맨 위로 돌아온다. 한 번에 옮기면 사이의 날짜가 화면에 나오지 않는다.
    private func scrollToEndAndBack(_ scroll: UIScrollView, reading screen: HostedScreen?) async throws {
        func glide(to wanted: CGFloat) async throws {
            while true {
                let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                let left = max(-scroll.adjustedContentInset.top, min(wanted, bottom)) - scroll.contentOffset.y
                if abs(left) <= 0.5 { return }
                scroll.contentOffset.y += left < 0 ? max(-60, min(-0.5, left * 0.12)) : min(60, max(0.5, left * 0.12))
                try await Task.sleep(for: .milliseconds(8))
            }
        }
        try await glide(to: .greatestFiniteMagnitude)
        if let screen { _ = screen.elements.count }
        try await Task.sleep(for: .milliseconds(250))
        try await glide(to: -.greatestFiniteMagnitude)
        if let screen { _ = screen.elements.count }
    }

    @Test("한 줄짜리 날짜 사이에 긴 날짜가 낀 폴더를 끝까지 내렸을 때, 화면이 멈추지 않아야 한다", .timeLimit(.minutes(1)), arguments: [45, 91])
    func scrollPastLongDay(count: Int) async throws {
        let (screen, scroll, _, _) = try await folder(days: [3, count, 6])
        try await scrollToEndAndBack(scroll, reading: nil)
        #expect(!screen.elements.isEmpty)
    }

    @Test("여섯 장인 날과 한 장인 날이 섞인 폴더를 접근성 요소를 읽으며 끝까지 내렸을 때, 화면이 멈추지 않아야 한다", .timeLimit(.minutes(1)))
    func scrollWhileReadingAccessibility() async throws {
        let (screen, scroll, _, _) = try await folder("folder-blog", days: (0..<14).map { $0 == 2 ? 1 : 6 }, keepingOthers: true)
        try await scrollToEndAndBack(scroll, reading: screen)
        #expect(!screen.elements.isEmpty)
    }

    @Test("보던 날짜 위로 화면 두 개 넘게 줄이 늘었을 때, 보던 사진이 제자리에 있어야 한다", .timeLimit(.minutes(1)))
    func keepsPlaceAfterLongShiftAbove() async throws {
        let (screen, scroll, editor, repository) = try await folder(days: [3, 6, 90])
        // 첫 날짜 한 줄, 둘째 날짜 두 줄을 지나 셋째 날짜로 열 줄 들어간다.
        scroll.contentOffset.y += CGFloat(1 + 2 + 10) * 128
        try await Task.sleep(for: .milliseconds(300))
        let watched = "[2-36]"
        let before = try await screen.find(cell: watched).accessibilityFrame.minY

        // 셋째 날짜의 아래쪽 45장(15줄)을 첫 날짜로 옮긴다. 보던 줄 위로 15줄이 생기고, 보던 날짜는 아래가 짧아진다.
        let firstDay = try await repository.photo(id: "day0-0").localClock
        var moving: [Photo] = []
        for order in 45..<90 { moving.append(try await repository.photo(id: "day2-\(order)")) }
        #expect(await BatchForm(target: BatchTarget(action: .day(firstDay), photos: moving), editor: editor).save())
        try await Task.sleep(for: .milliseconds(500))

        let after = try await screen.find(cell: watched).accessibilityFrame.minY
        #expect(abs(after - before) < 1, "보던 사진이 \(before)에서 \(after)로 밀렸다")
    }
}

/// 그리드 폭 390pt에서 칸은 높이 122pt, 한 줄은 간격까지 124pt다. 머리글은 24pt, 장소가 있으면 40pt로 둔다.
struct SectionTopsTests {
    private let photo: Photo
    private let sections: [PhotoGridSection]
    private let tops: SectionTops

    init() throws {
        photo = try #require(try MockLibrary.load().photos.first)
        sections = [
            .init(id: "a", header: .init(day: "a", places: ""), cells: Array(repeating: .init(photo: photo), count: 3)),
            .init(id: "b", header: .init(day: "b", places: "애월"), cells: Array(repeating: .init(photo: photo), count: 7)),
            .init(id: "c", header: nil, cells: Array(repeating: .init(photo: photo), count: 2)),
        ]
        tops = SectionTops(sections: sections, gridWidth: 390, headerHeights: .init(day: 24, dayAndPlaces: 40))
    }

    @Test("날짜의 위 끝을 셀 때, 머리글과 줄과 날짜 사이 간격을 그린 높이대로 더해야 한다")
    func addsDrawnHeights() {
        // a: 24 + 2 + 122 = 148, b: 40 + 2 + 124 * 3 - 2 = 412, c: 122. 날짜 사이는 2.
        #expect(close([tops.top(of: 0), tops.top(of: 1), tops.top(of: 2)], [0, 150, 564]))
        #expect(close([tops.top(of: "c") ?? -1], [564]))
        // 첫 날짜만 그리면 아래로 b와 c, 그 사이 간격이 남는다.
        #expect(close([tops.height(below: 0..<1), tops.height(below: 0..<0)], [2 + 412 + 2 + 122, 686]))
    }

    /// 칸 높이를 비율로 구해 소수 끝자리가 어긋날 수 있다.
    private func close(_ values: [CGFloat], _ expected: [CGFloat]) -> Bool {
        values.count == expected.count && zip(values, expected).allSatisfy { abs($0 - $1) < 0.01 }
    }

    @Test("그릴 범위를 정할 때, 범위에 걸친 날짜만 고르고 날짜 사이 간격에만 걸치면 고르지 않아야 한다")
    func picksOverlappingSections() {
        #expect(tops.indices(overlapping: 0...200) == 0..<2)
        #expect(tops.indices(overlapping: 148.5...149.5).isEmpty)
        #expect(tops.indices(overlapping: 600...2_000) == 2..<3)
    }

    @Test("긴 날짜의 일부만 범위에 걸칠 때, 걸친 줄의 칸만 만들어야 한다")
    func picksOverlappingRows() {
        // b의 첫 줄은 150 + 40 + 2 = 192에서 시작한다.
        #expect(tops.cells(of: sections[1], overlapping: 300...400) == 0..<6)
        #expect(tops.cells(of: sections[1], overlapping: 500...2_000) == 6..<7)
        #expect(tops.cells(of: sections[1], overlapping: 0...100).isEmpty)
    }
}

private extension HostedScreen {
    /// 장소 이름이 `place`인 칸.
    func find(cell place: String) async throws -> NSObject {
        for _ in 0..<200 {
            if let cell = elements.first(where: { $0.accessibilityLabel?.contains(place) == true }) { return cell }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("\(place) 칸이 없다")
        throw CancellationError()
    }
}
