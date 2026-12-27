import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

@MainActor
struct LargeThumbnailsTests {
    private let photoIds = (1...6).map { "photo-0\($0)" }

    @Test("넘겼을 때, 보이는 사진과 앞뒤만 들고 있고 지나간 사진은 놓아 주어야 한다", .timeLimit(.minutes(1)))
    func keepsOnlyNearby() async throws {
        let thumbnails = LargeThumbnails(repository: MockPhotoRepository(library: try .load()))

        thumbnails.show("photo-01", in: photoIds)
        try await waitUntil { thumbnails.loadedIds == ["photo-01", "photo-02"] }
        thumbnails.show("photo-02", in: photoIds)
        try await waitUntil { thumbnails.loadedIds == ["photo-01", "photo-02", "photo-03"] }
        thumbnails.show("photo-05", in: photoIds)
        #expect(Set(thumbnails.images.keys) == ["photo-04", "photo-05", "photo-06"])
        try await waitUntil { thumbnails.loadedIds == ["photo-04", "photo-05", "photo-06"] }

        thumbnails.releaseAll()
        #expect(thumbnails.images.isEmpty)
    }

    @Test("읽는 중에 지나갔을 때, 늦게 끝난 사진이 다시 들어오지 않아야 한다", .timeLimit(.minutes(1)))
    func lateReadIsDropped() async throws {
        let gate = Gate()
        let thumbnails = LargeThumbnails { _ in
            _ = await gate.enter()
            return UIImage()
        }
        thumbnails.show("photo-01", in: photoIds)
        await gate.waitForCalls(2)
        thumbnails.show("photo-06", in: photoIds)
        await gate.waitForCalls(4)
        for call in 1...4 { await gate.open(call) }

        try await waitUntil { thumbnails.loadedIds.count == 2 }
        try await Task.sleep(for: .milliseconds(20))
        #expect(Set(thumbnails.images.keys) == ["photo-05", "photo-06"])
    }

    @Test("한 장을 읽지 못했을 때, 실패로 보이고 다시 읽으면 나와야 한다", .timeLimit(.minutes(1)))
    func failedImageCanRetry() async throws {
        let repository = MockPhotoRepository(library: try .load(), trouble: .init(failedLargeThumbnailCount: 1))
        let thumbnails = LargeThumbnails(repository: repository)

        thumbnails.show("photo-01", in: ["photo-01"])
        try await waitUntil { if case .failed = thumbnails.images["photo-01"] { true } else { false } }
        thumbnails.retry("photo-01")
        try await waitUntil { thumbnails.loadedIds == ["photo-01"] }
    }
}

struct PhotoLibraryTests {
    private let mock: MockLibrary
    private let library: PhotoLibrary

    init() throws {
        mock = try .load()
        library = PhotoLibrary(
            photos: mock.photos, folders: mock.folders, tags: mock.tags, photoTags: mock.photoTags,
            memos: mock.memos, links: mock.links
        )
    }

    @Test("필름 사진을 열었을 때, 폴더 경로, 사람이 먼저인 태그, 메모, 링크, 같은 롤의 장 수가 나와야 한다")
    func readsFilmPhoto() throws {
        let info = try #require(library.info(of: "photo-40"))

        #expect(info.folderPath == ["여행", "2026.10 제주", "1일차"])
        #expect(info.tags.map(\.name) == ["엄마", "콩이", "카페"])
        #expect(info.memos.map(\.id) == ["memo-1"])
        #expect(info.links.map(\.title) == ["롤 #07 기록", "제주 글 2편"])
        #expect(info.roll?.photos.count == 7)
        #expect(info.photo.filmText == "Portra 400 · 롤 07")
    }

    @Test("정보가 거의 없는 사진을 열었을 때, 빈 값으로 나오고 없는 사진은 nil이어야 한다")
    func readsBarePhoto() throws {
        let info = try #require(library.info(of: "photo-05"))

        #expect(info.folderPath == ["받은 편지함"])
        #expect(info.tags.isEmpty && info.memos.isEmpty && info.links.isEmpty)
        #expect(info.roll == nil)
        #expect(info.photo.filmText == nil)
        #expect(info.photo.locationText == nil)
        #expect(library.info(of: "photo-none") == nil)
    }

    @Test("이름을 달지 않은 링크와 이름을 찾지 못한 위치는, 주소와 좌표로 보여야 한다")
    func fallsBackToRawValues() throws {
        #expect(library.info(of: "photo-21")?.links.map(\.title) == ["cafe.example"])
        let unnamed = try #require(mock.photos.first { $0.placeName == nil && $0.location != nil })
        #expect(unnamed.locationText?.wholeMatch(of: /-?\d+\.\d{4}, -?\d+\.\d{4}/) != nil)
    }

    @Test("아주 긴 EXIF를 나눴을 때, 이어 붙이면 원문과 한 글자도 다르지 않아야 한다", arguments: [0, 1, 999, 1_000, 1_001, 50_000])
    func chunksKeepText(count: Int) {
        let text = String(String(repeating: "가{\"a\":1}\n👩‍👩‍👧", count: count / 10 + 1).prefix(count))
        let chunks = text.chunks(ofCount: 1_000)

        #expect(chunks.joined() == text)
        #expect(chunks.allSatisfy { $0.count <= 1_000 })
    }
}

@MainActor
struct PhotoScreenReadTests {
    @Test("정보를 읽는 중이라 정보가 짧을 때도, 바깥 스크롤을 위아래로 끌 수 있고 위로는 움직이지 않아야 한다", .timeLimit(.minutes(1)))
    func shortInfoStillDrags() async throws {
        // 폴더 목록 읽기가 끝나지 않아 정보는 읽는 중으로 남는다.
        let repository = ScriptedRepository(base: MockPhotoRepository(library: try .load()), step: { _ in .wait })
        let screen = PhotoScreen(
            photoId: "photo-01", photoIds: ["photo-01", "photo-02"], origin: "받은 편지함",
            repository: repository, editor: PhotoEditor(repository: repository), showsInfo: true
        )
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: screen)
        window.isHidden = false
        defer { window.isHidden = true }
        try await waitUntil { window.rootViewController?.pager != nil }
        let pager = try #require(window.rootViewController?.pager)
        let scroll = try #require(
            sequence(first: pager.view as UIView, next: { $0.superview }).lazy.compactMap { $0 as? UIScrollView }.first
        )
        try await waitUntil { scroll.window != nil && scroll.bounds.height > 0 }
        await repository.gate.waitForCalls(1)
        window.layoutIfNeeded()
        let inset = scroll.adjustedContentInset
        #expect(scroll.contentSize.height + inset.top + inset.bottom <= scroll.bounds.height, "정보가 짧지 않아 이 경우를 보지 못한다")

        // 크기에 따라 튀기를 끄면 짧은 스크롤은 끌기를 시작하지 않아, 내려서 닫을 수 없다.
        #expect(scroll.isScrollEnabled)
        #expect(scroll.alwaysBounceVertical)
        scroll.contentOffset.y = 40 - inset.top
        #expect(scroll.contentOffset.y == -inset.top)
    }

    @Test("여러 장을 넘겼을 때, 사진 목록은 들어올 때 한 번만 읽어야 한다", .timeLimit(.minutes(1)))
    func readsOnceWhilePaging() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: try .load()))
        let photoIds = (1...6).map { "photo-0\($0)" }
        let screen = PhotoScreen(
            photoId: photoIds[0], photoIds: photoIds, origin: "받은 편지함",
            repository: repository, editor: PhotoEditor(repository: repository), showsInfo: true
        )
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: screen)
        window.isHidden = false
        defer { window.isHidden = true }
        try await waitUntil { window.rootViewController?.pager != nil }
        let pager = try #require(window.rootViewController?.pager)

        for _ in photoIds.dropFirst() {
            let shown = try #require(pager.viewControllers?.first)
            let next = try #require(pager.dataSource?.pageViewController(pager, viewControllerAfter: shown))
            pager.setViewControllers([next], direction: .forward, animated: false)
            pager.delegate?.pageViewController?(
                pager, didFinishAnimating: true, previousViewControllers: [shown], transitionCompleted: true
            )
            // 넘긴 사진의 정보가 그려지며 시작할 읽기를 기다린다.
            try await Task.sleep(for: .milliseconds(100))
            #expect(pager.viewControllers?.first === next)
        }
        let last = try #require(pager.viewControllers?.first)
        #expect(pager.dataSource?.pageViewController(pager, viewControllerAfter: last) == nil)
        #expect(await repository.photoReads.count == 1)
    }
}

/// 손가락 대신 `UIPageViewController`가 넘어가는 동안의 상태를 만들어, 값이 어긋나지 않는지 본다.
@MainActor
final class PagerTests {
    @MainActor @Observable
    final class Model {
        var selection = 1
        var redrawCount = 0
    }

    private struct Screen: View {
        @Bindable var model: Model

        var body: some View {
            Pager(ids: Array(1...5), selection: $model.selection) { Text("\($0) \(model.redrawCount)") }
                .accessibilityLabel("\(model.redrawCount)")
        }
    }

    private let model = Model()
    private let window: UIWindow
    private let pager: UIPageViewController

    init() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Screen(model: model))
        window.isHidden = false
        try await waitUntil { window.rootViewController?.pager != nil }
        self.window = window
        pager = try #require(window.rootViewController?.pager)
    }

    isolated deinit { window.isHidden = true }

    @Test("넘어가는 동안 다시 그려졌을 때, 넘긴 장을 예전 장으로 바꾸지 않아야 한다", .timeLimit(.minutes(1)))
    func redrawKeepsTurnedPage() async throws {
        let (old, next) = try turn()
        try await redraw()
        #expect(pager.viewControllers?.first === next)

        finish(from: old, completed: true)
        #expect(model.selection == 2)
        try await redraw()
        #expect(pager.viewControllers?.first === next)
    }

    @Test("끝났다는 알림이 오지 않았을 때도, 보이는 장으로 값을 맞추고 다음 선택을 받아야 한다", .timeLimit(.minutes(1)))
    func settlesWithoutNotification() async throws {
        let (old, next) = try turn()
        pager.delegate?.pageViewController?(pager, willTransitionTo: [next])
        try await waitUntil { model.selection == 2 }
        #expect(pager.viewControllers?.first === next)

        model.selection = 4
        try await waitUntil { pager.viewControllers?.first !== next }
        // 늦게 온 알림이 새로 고른 장을 되돌리지 않는다.
        finish(from: old, completed: true)
        #expect(model.selection == 4)
        #expect(try neighbors() == [3, 5])
    }

    @Test("넘기기를 취소했을 때, 값은 그대로이고 다음 선택을 받아야 한다", .timeLimit(.minutes(1)))
    func cancelKeepsSelection() async throws {
        let shown = try #require(pager.viewControllers?.first)
        let next = try #require(pager.dataSource?.pageViewController(pager, viewControllerAfter: shown))
        pager.delegate?.pageViewController?(pager, willTransitionTo: [next])
        finish(from: shown, completed: false)
        try await redraw()
        #expect(model.selection == 1)
        #expect(pager.viewControllers?.first === shown)

        model.selection = 3
        try await waitUntil { pager.viewControllers?.first !== shown }
        #expect(try neighbors() == [2, 4])
    }

    @Test("넘어가는 동안 바깥에서 다른 장을 골랐을 때, 넘긴 장이 아니라 고른 장이 남아야 한다", .timeLimit(.minutes(1)))
    func outsideChoiceWins() async throws {
        let (old, _) = try turn()
        model.selection = 4
        finish(from: old, completed: true)
        try await redraw()
        #expect(model.selection == 4)
        #expect(try neighbors() == [3, 5])
    }

    @Test("손가락으로 넘기는 중에 바깥에서 다른 장을 골랐을 때, 멈출 때까지 기다렸다가 고른 장을 보여줘야 한다", .timeLimit(.minutes(1)))
    func waitsWhileMoving() async throws {
        let coordinator = try #require(pager.delegate as? Pager<Int, Text>.Coordinator)
        let shown = try #require(pager.viewControllers?.first)
        coordinator.isMoving = { _ in true }
        model.selection = 4
        try await Task.sleep(for: .milliseconds(200))
        #expect(pager.viewControllers?.first === shown)
        #expect(model.selection == 4)

        coordinator.isMoving = { _ in false }
        try await waitUntil { pager.viewControllers?.first !== shown }
        #expect(try neighbors() == [3, 5])
        #expect(model.selection == 4)
    }

    @Test("끝났다는 알림 없이 두 번 이어 넘겼을 때, 두 번 모두 보이는 장으로 값을 맞춰야 한다", .timeLimit(.minutes(1)))
    func settlesEveryTurnWithoutNotification() async throws {
        for expected in [2, 3] {
            let (_, next) = try turn()
            pager.delegate?.pageViewController?(pager, willTransitionTo: [next])
            try await waitUntil { model.selection == expected }
            #expect(model.selection == expected)
            #expect(pager.viewControllers?.first === next)
        }
    }

    /// 손을 뗀 직후처럼, 보이는 장은 다음 장인데 끝났다는 알림은 아직 오지 않은 상태로 만든다.
    private func turn() throws -> (old: UIViewController, next: UIViewController) {
        let old = try #require(pager.viewControllers?.first)
        let next = try #require(pager.dataSource?.pageViewController(pager, viewControllerAfter: old))
        pager.setViewControllers([next], direction: .forward, animated: false)
        return (old, next)
    }

    private func finish(from old: UIViewController, completed: Bool) {
        pager.delegate?.pageViewController?(
            pager, didFinishAnimating: true, previousViewControllers: [old], transitionCompleted: completed
        )
    }

    private func redraw() async throws {
        model.redrawCount += 1
        try await Task.sleep(for: .milliseconds(100))
    }

    /// 보이는 장의 앞뒤.
    private func neighbors() throws -> [Int] {
        let shown = try #require(pager.viewControllers?.first)
        return [
            pager.dataSource?.pageViewController(pager, viewControllerBefore: shown),
            pager.dataSource?.pageViewController(pager, viewControllerAfter: shown),
        ].compactMap { $0.flatMap { Mirror(reflecting: $0).descendant("id") as? Int } }
    }
}

@MainActor
struct PhotoPagerAccessibilityTests {
    private let photoIds = ["photo-01", "photo-02", "photo-03"]

    @Test("큰 사진을 읽는 중이거나 읽지 못했을 때도, VoiceOver로 앞뒤 사진으로 넘길 수 있어야 한다", arguments: [true, false])
    func turnsPageWithoutImage(isLoading: Bool) async throws {
        let thumbnails = LargeThumbnails { _ in
            if isLoading { try await Task.sleep(for: .seconds(60)) }
            throw URLError(.notConnectedToInternet)
        }
        var shownId = photoIds[0]
        let pager = PhotoPager(
            photoIds: photoIds,
            photoId: Binding { shownId } set: { shownId = $0 },
            thumbnails: thumbnails, liveVideos: LiveVideos { _, _ in }, videos: .unavailable, original: ZoomedOriginal { _ in throw CancellationError() }, fill: 0, photo: { _ in nil }
        )
        let screen = try HostedScreen(pager)
        if !isLoading {
            try await waitUntil { if case .failed = thumbnails.images[photoIds[0]] { true } else { false } }
        }

        let adjustable = { screen.elements.first { $0.accessibilityTraits.contains(.adjustable) } }
        try await waitUntil { adjustable() != nil }
        let element = try #require(adjustable())
        #expect(element.accessibilityValue == "3장 중 1번째")
        element.accessibilityIncrement()
        #expect(shownId == photoIds[1])
        element.accessibilityDecrement()
        #expect(shownId == photoIds[0])
    }
}

/// 폭 390pt에서 칸은 높이 122pt, 한 줄은 간격까지 124pt다. 여기서는 머리글을 24pt로 둔다.
@MainActor
struct VisibleSectionsTests {
    private let photo: Photo
    private let visible = VisibleSections()

    init() throws {
        photo = try #require(try MockLibrary.load().photos.first)
    }

    @Test("위쪽에 날짜가 생겼을 때, 온전히 보이는 맨 위의 줄이 있는 날짜를 보던 높이에 맞춰야 한다")
    func anchorsTopmostVisibleRow() {
        let before = [section("c", 1), section("b", 2), section("a", 1)]
        layOut(before, scrolledBy: 100)

        // 맨 위 날짜는 줄이 화면 위로 걸쳐 있어 두 번째 날짜를 쓴다. 높이는 24 + 2 + 124 * 2 - 2.
        let place = visible.place(from: before, to: [section("d", 1)] + before)
        #expect(place == .init(id: "b", anchor: UnitPoint(x: 0, y: 50.0 / (600 - 272))))
    }

    @Test("보던 날짜에서 줄이 빠졌을 때, 줄어든 높이로 맞춰야 한다")
    func usesHeightAfterChange() {
        let before = [section("b", 3), section("a", 1)]
        layOut(before, scrolledBy: 0)

        let place = visible.place(from: before, to: [section("c", 1), section("b", 2), section("a", 1)])
        #expect(place == .init(id: "b", anchor: UnitPoint(x: 0, y: 0)))
        layOut(before, scrolledBy: 20)
        let scrolled = visible.place(from: before, to: [section("c", 1), section("b", 2), section("a", 1)])
        #expect(scrolled == .init(id: "b", anchor: UnitPoint(x: 0, y: -20.0 / (600 - 272))))
    }

    @Test("보던 줄이 사라졌을 때, 그 아래에서 온전히 보이는 날짜에 맞춰야 한다")
    func skipsRemovedRow() {
        let before = [section("c", 2), section("b", 1), section("a", 1)]
        layOut(before, scrolledBy: 100)

        // 첫 날짜는 둘째 줄부터 온전히 보이는데, 한 장이 다른 날짜로 가며 그 줄이 사라진다.
        let place = visible.place(from: before, to: [section("d", 1), section("c", 1), section("b", 1), section("a", 1)])
        #expect(place?.id == "b")
    }

    @Test("보던 줄의 자리가 그대로일 때, 스크롤하지 않아야 한다")
    func keepsStillWhenNothingMoves() {
        let before = [section("c", 1), section("b", 2), section("a", 1)]
        layOut(before, scrolledBy: 100)

        #expect(visible.place(from: before, to: before) == nil)
        // 보던 날짜와 그 아래에서만 바뀌었다.
        #expect(visible.place(from: before, to: [before[0], section("b", 1), section("a", 2)]) == nil)
        // 위쪽 날짜가 하나 생기고 하나 없어져 줄 수와 머리글 수가 같다.
        #expect(visible.place(from: before, to: [section("d", 1), before[1], before[2]]) == nil)
        #expect(visible.place(from: before, to: [section("z", 1)]) == nil)
    }

    @Test("위쪽 머리글에 장소만 생겼을 때도, 큰 글자에서는 머리글이 길어지니 보던 높이에 맞춰야 한다")
    func countsPlaceHeaders() {
        let before = [section("c", 1), section("b", 2), section("a", 1)]
        layOut(before, scrolledBy: 100)

        let place = visible.place(from: before, to: [section("c", 1, places: "애월"), before[1], before[2]])
        #expect(place?.id == "b")
    }

    @Test("날짜가 사라졌을 때, 스크롤해서 나간 날짜만 치우고 다른 화면에 가려진 날짜는 남기며 돌아오면 되살려야 한다")
    func removesOnlyScrolledOutSections() {
        layOut([section("c", 1), section("b", 2), section("a", 4), section("z", 1)], scrolledBy: 200)
        let frames = visible.frames
        for id in ["c", "b", "a", "z"] { visible.disappeared(id) }
        #expect(Set(visible.frames.keys) == ["b", "a"])
        for id in ["c", "b", "a", "z"] { visible.appeared(id) }
        #expect(visible.frames == frames)
    }

    @Test("거르기로 사라진 날짜의 예전 자리에 다른 날짜가 왔을 때, 보이는 날짜의 칸을 줘야 한다")
    func ignoresHiddenSections() throws {
        let hidden = section("b", 1)
        let shown = PhotoGridSection(id: "a", header: hidden.header, cells: [.init(photo: try photo.changing(id: "shown", [:]))])
        layOut([hidden], scrolledBy: 0)
        visible.appeared("b")
        visible.disappeared("b")
        visible.frames["a"] = visible.frames["b"]
        visible.appeared("a")
        #expect(visible.cell(at: CGPoint(x: 10, y: 80), in: [hidden, shown])?.id == "shown")
    }

    private func section(_ id: String, _ rowCount: Int, places: String = "") -> PhotoGridSection {
        PhotoGridSection(
            id: id,
            header: .init(day: id, places: places),
            cells: Array(repeating: PhotoGridCell(photo: photo), count: rowCount * 3)
        )
    }

    private func layOut(_ sections: [PhotoGridSection], scrolledBy offset: CGFloat) {
        visible.viewport = .init(gridTop: -offset, height: 600)
        var top: CGFloat = 0
        for section in sections {
            let height = 24 + CGFloat(section.cells.count / 3) * 124
            visible.frames[section.id] = CGRect(x: 0, y: top, width: 390, height: height)
            top += height + 2
        }
    }
}

extension UIViewController {
    var pager: UIPageViewController? {
        self as? UIPageViewController ?? children.lazy.compactMap(\.pager).first
    }
}

private extension LargeThumbnails {
    var loadedIds: Set<Photo.ID> {
        Set(images.compactMap { id, image in if case .loaded = image { id } else { nil } })
    }
}
