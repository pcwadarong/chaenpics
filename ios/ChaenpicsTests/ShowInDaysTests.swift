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

    @Test("여러 칸을 뒤쪽부터 골랐을 때, 보러 갈 칸은 고른 순서와 상관없이 그리드의 맨 앞 칸이어야 한다")
    func firstCellInGrid() {
        let cells = library.photos.prefix(3).map { PhotoGridCell(photo: $0) }
        var selection = PhotoSelection.selecting(cells[2], in: nil)
        selection = PhotoSelection.selecting(cells[1], in: selection)
        let selected = selection.selected(in: cells)

        #expect(selected.cells.map(\.id) == [cells[2].id, cells[1].id], "고른 순서는 그대로 둔다")
        #expect(selected.firstInGrid?.id == cells[1].id)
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

    @Test("날짜별 탭을 연 뒤에 생긴 사진을 보러 왔을 때, 탭이 다시 읽은 뒤 그 사진의 날로 가야 한다", .timeLimit(.minutes(1)))
    func photoAddedAfterTabOpened() async throws {
        let repository = MockPhotoRepository(library: library)
        _ = try await repository.trashPhotos(["photo-28"], keeping: [], confirmedCount: 1, changeId: "hide-28")
        let screen = try HostedScreen(TabsHost(repository: repository, editor: PhotoEditor(repository: repository), photoId: "photo-28") {
            // 편집기를 거치지 않고 저장소에만 생긴다. 다른 기기에서 올린 사진처럼 받아 둔 목록에 없다.
            _ = try? await repository.restorePhotos(["photo-28"], confirmedCount: 1, changeId: "show-28")
        })
        try await openThenLeaveDays(screen)

        try await screen.tap("보러 가기")
        try await screen.find("2026.10")
        try await waitUntil { screen.element("월")?.isSelected == true }
    }

    @Test("날짜별 탭을 연 뒤에 날짜를 바꾼 사진을 보러 왔을 때, 바뀐 날로 가야 한다", .timeLimit(.minutes(1)))
    func photoRedatedAfterTabOpened() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let moved = try #require(library.photos.first { $0.id == "photo-01" }).takenAtMoved(to: gmtDay("2025-02-28"))
        let screen = try HostedScreen(TabsHost(repository: repository, editor: editor, photoId: "photo-01") {
            try? await editor.save(PhotoEdits(takenAtOverride: moved), for: "photo-01")
        })
        try await openThenLeaveDays(screen)

        try await screen.tap("보러 가기")
        try await screen.find("2025.02")
        try await waitUntil { screen.element("월")?.isSelected == true }
        #expect(!screen.exists("2026.12"))
    }

    /// 날짜별 탭이 처음 읽기를 마친 뒤 다른 탭으로 간다.
    private func openThenLeaveDays(_ screen: HostedScreen) async throws {
        try await screen.find("2026.12.18 금, 사진 2장")
        try await screen.tap("다른 탭으로")
        try await screen.find("보러 가기")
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

/// `RootView`처럼 탭을 옮긴다. 다른 탭에서 `beforeReveal`을 한 뒤 사진을 보러 날짜별 탭으로 간다.
private struct TabsHost: View {
    enum Tab { case other, days }

    let repository: any PhotoRepository
    let editor: PhotoEditor
    let photoId: Photo.ID
    let beforeReveal: @MainActor () async -> Void

    @State private var tab = Tab.days
    @State private var reveal: DaysReveal?

    var body: some View {
        TabView(selection: $tab) {
            Button("보러 가기") {
                Task {
                    await beforeReveal()
                    reveal = DaysReveal(photoId: photoId)
                    tab = .days
                }
            }
            .toolbar(.hidden, for: .tabBar)
            .tag(Tab.other)
            DaysTab(repository: repository, editor: editor, reveal: reveal)
                .overlay(alignment: .bottom) { Button("다른 탭으로") { tab = .other } }
                .toolbar(.hidden, for: .tabBar)
                .tag(Tab.days)
        }
    }
}

/// "날짜별에서 보기"가 받아 둔 목록에 없는 사진을 찾는 순서. 화면은 그리지 않는다.
@MainActor
struct RevealSearchTests {
    /// 읽기를 실패하게 할 수 있는 날짜별 목록.
    private final class Reads: @unchecked Sendable {
        var fails = false
        var count = 0
        /// 켜면 다음 읽기가 목록을 받은 뒤 돌려주기 전에 `gate`가 열릴 때까지 멈춘다.
        var holdsNext = false
        let gate = Gate()
    }

    private let base: MockPhotoRepository
    private let reads: Reads
    private let loader: Loader<DaysLibrary>

    init() throws {
        let base = MockPhotoRepository(library: try .load())
        let reads = Reads()
        self.reads = reads
        self.base = base
        loader = Loader(editor: PhotoEditor(repository: base)) {
            reads.count += 1
            if reads.fails { throw URLError(.notConnectedToInternet) }
            let holds = reads.holdsNext
            reads.holdsNext = false
            let library = DaysLibrary(
                days: PhotoDays(photos: try await base.allPhotos(), memos: []), folders: try await base.folders(),
                tags: try await base.tags(), photoTags: try await base.photoTags(), inboxId: try await base.inboxFolderId()
            )
            if holds { _ = await reads.gate.enter() }
            return library
        }
    }

    /// 탭을 연 뒤에 photo-28을 휴지통에서 꺼내, 받아 둔 목록에는 없고 새로 읽으면 있게 한다.
    /// 같은 시험에서 두 번 부르면 `round`로 변경 id를 가른다.
    private func photoAddedAfterLoad(round: Int = 1) async throws {
        _ = try await base.trashPhotos(["photo-28"], confirmedCount: nil, changeId: "away-\(round)")
        await loader.load()
        _ = try await base.restorePhotos(["photo-28"], confirmedCount: nil, changeId: "back-\(round)")
    }

    /// 요청이 시작한 읽기가 끝날 때까지 기다린다.
    private func settle(_ search: RevealSearch) async {
        for _ in 0..<200 where search.isReading { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test("받아 둔 목록에 없는 사진을 보러 왔을 때, 이미 읽는 중이어도 새로 읽고 그 읽기에서 찾아 그날로 가야 한다")
    func readsAgainForNewPhoto() async throws {
        _ = try await base.trashPhotos(["photo-28"], confirmedCount: nil, changeId: "away")
        await loader.load()
        // 요청보다 먼저 시작한 읽기. photo-28이 없는 목록을 이미 받고 멈춰 있다.
        reads.holdsNext = true
        let earlier = Task { await loader.load() }
        await reads.gate.waitForCalls(1)
        _ = try await base.restorePhotos(["photo-28"], confirmedCount: nil, changeId: "back")

        let search = RevealSearch(loader: loader)
        var found: [Date] = []
        search.start(DaysReveal(photoId: "photo-28")) { _, day in found.append(day) }
        #expect(loader.isLoading && search.isReading, "앞선 읽기를 기다리지 않고 새로 읽는다")
        await settle(search)
        await reads.gate.open(1)
        await earlier.value
        #expect(found == [try gmtDay("2026-10-01")] && search.pending == nil)
    }

    @Test("새로 읽어도 끝내 없는 사진일 때, 요청이 남지 않고 보던 날로 가지 않아야 한다")
    func dropsMissingPhoto() async throws {
        await loader.load()
        let search = RevealSearch(loader: loader)
        var found = 0
        search.start(DaysReveal(photoId: "photo-none")) { _, _ in found += 1 }
        await settle(search)
        #expect(search.pending == nil && !search.isReading && found == 0)
        // 뒤에 목록이 바뀌어도 다시 읽지 않는다.
        let count = reads.count
        search.search { _, _ in found += 1 }
        #expect(reads.count == count && found == 0)
    }

    @Test("새로 읽기가 실패했을 때, 요청을 남겼다가 다음에 성공한 읽기에서 찾아야 한다")
    func keepsRequestAfterFailedRead() async throws {
        try await photoAddedAfterLoad()
        let search = RevealSearch(loader: loader)
        var found: [Date] = []
        let reveal = DaysReveal(photoId: "photo-28")
        reads.fails = true
        search.start(reveal) { _, day in found.append(day) }
        await settle(search)
        #expect(search.pending == reveal && found.isEmpty)

        reads.fails = false
        await loader.load()
        search.search { _, day in found.append(day) }
        #expect(found == [try gmtDay("2026-10-01")] && search.pending == nil)
    }

    @Test("찾는 사이에 다른 요청이 오거나 사용자가 다른 날로 갔을 때, 옛 요청은 늦게 끝난 읽기로도 그날로 가지 않아야 한다")
    func dropsOldRequest() async throws {
        try await photoAddedAfterLoad()
        let search = RevealSearch(loader: loader)
        var found: [Photo.ID] = []
        search.start(DaysReveal(photoId: "photo-28")) { reveal, _ in found.append(reveal.photoId) }
        let next = DaysReveal(photoId: "photo-01")
        search.start(next) { reveal, _ in found.append(reveal.photoId) }
        await settle(search)
        #expect(found == ["photo-01"])

        // 새로 읽으면 찾을 수 있는 사진이라, 취소하지 않았다면 늦게 끝난 읽기가 그날로 간다.
        try await photoAddedAfterLoad(round: 2)
        let loaded = loader.loadedCount
        search.start(DaysReveal(photoId: "photo-28")) { reveal, _ in found.append(reveal.photoId) }
        #expect(search.isReading)
        search.cancel()
        for _ in 0..<200 where loader.loadedCount == loaded { try? await Task.sleep(for: .milliseconds(10)) }
        // 읽기를 마친 Task가 이어서 찾기까지 돌 틈을 준다.
        try await Task.sleep(for: .milliseconds(50))
        #expect(loader.loadedCount > loaded && loader.value?.days.date(of: "photo-28") != nil)
        #expect(search.pending == nil && found == ["photo-01"])
    }
}
