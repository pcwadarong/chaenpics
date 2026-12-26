import CoreGraphics
import Foundation
import Testing
@testable import Chaenpics

/// 세운 아이폰(393×852pt)에 가로 4:3 사진을 맞추면 393×295pt다.
struct PhotoZoomTests {
    private let container = CGSize(width: 393, height: 852)
    private let content = CGSize(width: 393, height: 294.75)

    @Test("두 손가락으로 벌리면, 손가락 사이에 있던 사진의 점이 손가락 아래에 남아야 한다")
    func pinchKeepsPointUnderFingers() {
        let anchor = CGPoint(x: 100, y: 0)
        let zoom = PhotoZoom.pinched(from: PhotoZoom(), ratio: 2, anchor: anchor, to: anchor, content: content, container: container)
        #expect(zoom.scale == 2)
        // 사진의 x 100이 2배가 되면 200이라, 100만큼 되돌려야 손가락 아래에 남는다.
        #expect(zoom.offset == CGSize(width: -100, height: 0))
    }

    @Test("벌린 채 두 손가락을 옮기면, 사진도 그만큼 따라가야 한다")
    func pinchMovesWithFingers() {
        let start = PhotoZoom(scale: 2, offset: CGSize(width: -40, height: 0))
        let zoom = PhotoZoom.pinched(
            from: start, ratio: 1, anchor: CGPoint(x: 0, y: 0), to: CGPoint(x: 30, y: 0), content: content, container: container
        )
        #expect(zoom.offset.width == -10)
    }

    @Test("원래보다 작게 오므리면 덜 따라가고, 놓으면 원래 크기 가운데로 돌아와야 한다")
    func pinchBelowOneReturns() {
        let zoom = PhotoZoom.pinched(from: PhotoZoom(), ratio: 0.5, anchor: .zero, to: .zero, content: content, container: container)
        #expect(zoom.scale > 0.5 && zoom.scale < 1)
        #expect(zoom.settled(content: content, container: container) == PhotoZoom())
    }

    @Test("4배를 넘게 벌리면 덜 따라가고, 놓으면 4배로 돌아와야 한다")
    func pinchAboveMaxReturns() {
        let zoom = PhotoZoom.pinched(from: PhotoZoom(), ratio: 8, anchor: .zero, to: .zero, content: content, container: container)
        #expect(zoom.scale > PhotoZoom.maxScale && zoom.scale < 8)
        #expect(zoom.settled(content: content, container: container).scale == PhotoZoom.maxScale)
    }

    @Test("커진 사진을 끌면 사진 끝이 화면 끝에 닿을 때까지만 옮겨지고, 놓으면 그 안으로 돌아와야 한다")
    func panStopsAtEdges() {
        let start = PhotoZoom(scale: 2, offset: .zero)
        // 2배면 786×590pt라 가로로 196.5pt까지 옮긴다. 세로는 화면보다 작아 가운데에 둔다.
        #expect(PhotoZoom.limits(scale: 2, content: content, container: container) == CGSize(width: 196.5, height: 0))
        let inside = PhotoZoom.panned(from: start, by: CGSize(width: 100, height: 0), content: content, container: container)
        #expect(inside.offset.width == 100)

        let beyond = PhotoZoom.panned(from: start, by: CGSize(width: 400, height: 80), content: content, container: container)
        #expect(beyond.offset.width > 196.5 && beyond.offset.width < 400)
        #expect(beyond.offset.height > 0 && beyond.offset.height < 80)
        let settled = beyond.settled(content: content, container: container)
        #expect(settled.offset == CGSize(width: 196.5, height: 0))
    }

    @Test("끌다 놓으면 놓을 때의 속도만큼 조금 더 가되 끝을 넘지 않아야 한다")
    func panGlides() {
        let zoom = PhotoZoom(scale: 2, offset: CGSize(width: 50, height: 0))
        let glided = zoom.settled(content: content, container: container, velocity: CGSize(width: 500, height: 0))
        #expect(glided.offset.width == 50 + 500 * PhotoZoom.glide)
        let fast = zoom.settled(content: content, container: container, velocity: CGSize(width: 10_000, height: 0))
        #expect(fast.offset.width == 196.5)
    }

    @Test("두 번 누르면 누른 곳이 커지고 가로 사진은 화면 높이를 채우며, 다시 두 번 누르면 원래대로 돌아와야 한다")
    func doubleTapTogglesZoom() {
        let zoomed = PhotoZoom().doubleTapped(at: CGPoint(x: 100, y: 0), content: content, container: container)
        // 852 / 294.75 ≈ 2.89배면 세로가 화면을 채운다.
        #expect(abs(zoomed.scale - 852 / 294.75) < 0.001)
        #expect(zoomed.offset.width < 0)
        #expect(zoomed.isZoomed)
        #expect(zoomed.doubleTapped(at: .zero, content: content, container: container) == PhotoZoom())

        // 세로 사진은 이미 폭을 채워 적어도 2배로 키운다.
        let portrait = CGSize(width: 393, height: 524)
        #expect(PhotoZoom().doubleTapped(at: .zero, content: portrait, container: container).scale == PhotoZoom.doubleTapScale)
    }

    @Test("커져 있거나 벌리는 중에는 장 넘기기와 정보 올리기를 받지 않고, 원래 크기에서는 지금처럼 받아야 한다")
    func gesturesWhileZoomed() {
        #expect(PhotoZoom.gestures(isZoomed: false, isPinching: false) == .init(turnsPage: true, liftsInfo: true, movesPhoto: false))
        #expect(PhotoZoom.gestures(isZoomed: true, isPinching: false) == .init(turnsPage: false, liftsInfo: false, movesPhoto: true))
        #expect(PhotoZoom.gestures(isZoomed: false, isPinching: true) == .init(turnsPage: false, liftsInfo: false, movesPhoto: false))
        #expect(PhotoZoom.gestures(isZoomed: true, isPinching: true) == .init(turnsPage: false, liftsInfo: false, movesPhoto: false))
    }

    @Test("사진만 보일 때, 장이 멈춰 있고 그림을 받은 뒤에만 키울 수 있어야 한다")
    func canZoomOnlyOnSettledPhoto() {
        #expect(PhotoZoom.canZoom(infoProgress: 0, isTurning: false, isLoaded: true))
        #expect(!PhotoZoom.canZoom(infoProgress: 0.2, isTurning: false, isLoaded: true))
        #expect(!PhotoZoom.canZoom(infoProgress: 0, isTurning: true, isLoaded: true))
        #expect(!PhotoZoom.canZoom(infoProgress: 0, isTurning: false, isLoaded: false))
    }

    @Test("1600px 썸네일보다 화면 픽셀이 많아질 만큼 키웠고 원본이 더 클 때만 원본을 받아야 한다")
    func sharperOnlyWhenBlurry() {
        // 393pt × 3 = 1179px. 1600px은 1.36배까지 선명하다.
        func needs(_ scale: CGFloat, original: CGFloat = 4032) -> Bool {
            PhotoZoom.needsSharper(scale: scale, fittedEdge: 393, displayScale: 3, imageEdge: 1600, originalEdge: original)
        }
        #expect(!needs(1.3))
        #expect(needs(2))
        #expect(!needs(4, original: 1600))
        #expect(!needs(4, original: 1700))
        // 세로로 긴 사진은 1배에서도 썸네일이 모자라지만, 원래 크기로 놓일 때는 받지 않는다.
        #expect(!PhotoZoom.needsSharper(scale: 1, fittedEdge: 715, displayScale: 3, imageEdge: 1600, originalEdge: 4032))
        #expect(PhotoZoom.needsSharper(scale: 1.5, fittedEdge: 715, displayScale: 3, imageEdge: 1600, originalEdge: 4032))
    }
}

@MainActor
struct ZoomedOriginalTests {
    private actor Calls {
        var count = 0
        func add() { count += 1 }
    }

    @Test("원본을 받지 못하면 같은 사진에서 다시 받지 않고, 원래 크기로 돌아갔거나 다른 사진에 다녀오면 한 번 더 받아야 한다")
    func retriesOnlyAfterReset() async throws {
        let calls = Calls()
        let original = ZoomedOriginal { _ in
            await calls.add()
            throw URLError(.fileDoesNotExist)
        }
        let photo = Photo.exported("photo")
        original.load(photo)
        try await waitUntil { original.failed }
        original.load(photo)
        original.load(photo)
        #expect(await calls.count == 1)

        original.retryAfterFailure()
        original.load(photo)
        try await waitUntil { await calls.count == 2 && original.failed }

        original.release()
        original.load(photo)
        try await waitUntil { await calls.count == 3 }
        #expect(original.image(of: photo.id) == nil)
    }
}
