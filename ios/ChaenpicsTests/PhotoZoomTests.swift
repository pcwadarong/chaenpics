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

/// 아래로 끌거나 오므리는 손가락을 iOS의 닫기에 넘기는지. 넘기면 놓을 때 iOS가 닫을지 정한다.
struct PhotoDismissTests {
    private func yields(
        _ motion: PhotoZoom.DismissMotion, canDismiss: Bool = true, info: CGFloat = 0, zoomed: Bool = false, pinching: Bool = false
    ) -> Bool {
        PhotoZoom.yieldsToDismiss(motion, canDismiss: canDismiss, infoProgress: info, isZoomed: zoomed, isPinching: pinching)
    }

    private func drag(_ dx: CGFloat, _ dy: CGFloat) -> PhotoZoom.DismissMotion { .drag(velocity: CGVector(dx: dx, dy: dy)) }

    @Test("사진만 보이고 원래 크기면 아래로 끌기와 오므리기는 닫기로 가고, 위로 끌기, 옆으로 끌기, 벌리기는 사진 화면이 받아야 한다")
    func yieldsDownAndPinchIn() {
        #expect(yields(drag(0, 40)))
        #expect(yields(drag(-30, 400)))
        #expect(yields(.pinch(scale: 0.98, velocity: -0.1)))
        #expect(!yields(drag(0, -40)))
        #expect(!yields(drag(400, 100)))
        #expect(!yields(drag(100, 100)))
        #expect(!yields(drag(0, 0)))
        #expect(!yields(.pinch(scale: 1.02, velocity: 0.5)))
        // 시작하는 순간 빠르기가 0이면 배율로 본다.
        #expect(yields(.pinch(scale: 0.97, velocity: 0)))
        #expect(!yields(.pinch(scale: 1.03, velocity: 0)))
        #expect(!yields(.pinch(scale: 1, velocity: 0)))
        // 벌렸다가 오므리는 쪽으로 돌아선 손가락은 빠르기의 방향을 따른다.
        #expect(yields(.pinch(scale: 1.03, velocity: -0.4)))
    }

    @Test("커져 있거나 벌리는 중이면 아래로 끌기는 사진을 옮기고 오므리기는 작게 하며, 그 손가락으로는 닫히지 않아야 한다")
    func keepsWhileZoomed() {
        #expect(!yields(drag(0, 400), zoomed: true))
        #expect(!yields(.pinch(scale: 0.9, velocity: -2), zoomed: true))
        #expect(!yields(.pinch(scale: 0.9, velocity: -2), pinching: true))
        #expect(!yields(drag(0, 400), pinching: true))
    }

    @Test("정보가 조금이라도 올라와 있으면 아래로 끌기는 정보만 닫고, 칸에서 커져 들어오지 않았으면 넘기지 않아야 한다")
    func keepsWithInfoOrWithoutZoomTransition() {
        #expect(!yields(drag(0, 400), info: 1))
        #expect(!yields(drag(0, 400), info: 0.02))
        #expect(!yields(.pinch(scale: 0.9, velocity: -2), info: 1))
        #expect(!yields(drag(0, 400), canDismiss: false))
        #expect(!yields(.pinch(scale: 0.9, velocity: -2), canDismiss: false))
    }
}

@MainActor
struct ZoomedOriginalTests {
    private actor Calls {
        var count = 0
        func add() { count += 1 }
    }

    @Test("원본을 받지 못하면 같은 사진에서 다시 받지 않고, 원래 크기에서 다시 키우기 시작했거나 다른 사진에 다녀오면 한 번 더 받아야 한다")
    func retriesOnlyAfterNewZoom() async throws {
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

        original.beginZoom()
        original.load(photo)
        try await waitUntil { await calls.count == 2 && original.failed }

        original.release()
        original.load(photo)
        try await waitUntil { await calls.count == 3 }
        #expect(original.image(of: photo.id, editJson: nil) == nil)
    }

    @Test("받는 동안 원래 크기로 돌아왔다가 그 뒤에 실패가 와도, 다시 키우기 시작하면 한 번 더 받아야 한다")
    func failureAfterZoomOutStillRetries() async throws {
        let gate = Gate()
        let original = ZoomedOriginal { _ in
            _ = await gate.enter()
            throw URLError(.timedOut)
        }
        let photo = Photo.exported("photo")
        original.load(photo)
        await gate.waitForCalls(1)
        // 원래 크기로 돌아온 때다. 아직 실패를 모른다.
        await gate.open(1)
        try await waitUntil { original.failed }

        original.beginZoom()
        original.load(photo)
        await gate.waitForCalls(2)
        await gate.open(2)
        try await waitUntil { original.failed }
    }
}

/// 손가락 동작마다 확대가 어떻게 바뀌는지. 세운 아이폰에 가로 4:3 사진이다.
struct ZoomTrackingTests {
    private let container = CGSize(width: 393, height: 852)
    private let content = CGSize(width: 393, height: 294.75)

    private func pinch(_ tracking: inout ZoomTracking, _ ratio: CGFloat, ended: Bool = false, canZoom: Bool = true) -> ZoomTracking.Step {
        tracking.pinch(ratio: ratio, at: .zero, phase: ended ? .ended : .moved, canZoom: canZoom, content: content, container: container)
    }

    private func pinch(
        _ tracking: inout ZoomTracking, _ ratio: CGFloat, at point: CGPoint, _ phase: ZoomTracking.PinchPhase
    ) -> ZoomTracking.Step {
        tracking.pinch(ratio: ratio, at: point, phase: phase, canZoom: true, content: content, container: container)
    }

    @Test("한 손가락을 먼저 떼어 끝의 자리가 마지막 두 손가락 가운데와 달라도, 놓는 순간 사진이 옆으로 움직이지 않아야 한다")
    func endPositionDoesNotMovePhoto() {
        var tracking = ZoomTracking()
        let center = CGPoint(x: 40, y: 0)
        _ = pinch(&tracking, 1, at: center, .moved)
        _ = pinch(&tracking, 2, at: center, .moved)
        let before = tracking.zoom
        // 남은 손가락은 가운데에서 150pt 떨어져 있다.
        let settled = pinch(&tracking, 2, at: CGPoint(x: 190, y: 0), .ended).settled
        #expect(tracking.zoom == before)
        #expect(settled == before.settled(content: content, container: container))
        #expect(settled?.offset == before.offset)
    }

    @Test("끝에서 위치를 쓰지 않아도, 1배 아래로 오므렸다 놓으면 원래대로, 4배를 넘겨 벌렸다 놓으면 4배로 와야 한다")
    func endStillSettlesRange() {
        var small = ZoomTracking()
        _ = pinch(&small, 0.5, at: .zero, .moved)
        #expect(pinch(&small, 0.5, at: CGPoint(x: 100, y: 0), .ended).settled == PhotoZoom())

        var large = ZoomTracking()
        _ = pinch(&large, 8, at: .zero, .moved)
        #expect(pinch(&large, 8, at: CGPoint(x: 100, y: 0), .ended).settled?.scale == PhotoZoom.maxScale)
    }

    @Test("한 손가락을 뗐다가 다른 자리에 다시 대도 사진이 튀지 않고, 그 뒤로는 손가락을 따라가야 한다")
    func regrabDoesNotJump() {
        var tracking = ZoomTracking()
        _ = pinch(&tracking, 1, at: .zero, .moved)
        _ = pinch(&tracking, 2, at: .zero, .moved)
        let before = tracking.zoom
        // 다시 댄 두 손가락의 가운데는 120pt 옆이고, 배율은 1부터 다시 센다.
        let step = pinch(&tracking, 1, at: CGPoint(x: 120, y: 0), .regrabbed)
        #expect(!step.beginsZoom)
        #expect(tracking.zoom == before)
        _ = pinch(&tracking, 1, at: CGPoint(x: 130, y: 0), .moved)
        #expect(tracking.zoom.offset.width == before.offset.width + 10)
        _ = pinch(&tracking, 1.5, at: CGPoint(x: 130, y: 0), .moved)
        #expect(tracking.zoom.scale == 3)
    }

    @Test("원래 크기에서 벌리거나 두 번 누르기 시작할 때만 새 확대로 쳐야 한다")
    func beginsZoomOnlyFromOriginalSize() {
        var tracking = ZoomTracking()
        #expect(pinch(&tracking, 1.5).beginsZoom)
        #expect(!pinch(&tracking, 2).beginsZoom)
        let settled = pinch(&tracking, 2, ended: true).settled
        #expect(settled?.scale == 2)
        tracking.settle(to: settled!)
        #expect(!pinch(&tracking, 1.2).beginsZoom)
        _ = pinch(&tracking, 0.3, ended: true)

        var tapped = ZoomTracking()
        #expect(tapped.doubleTap(at: .zero, content: content, container: container).beginsZoom)
    }

    @Test("커진 채 정보가 열려 확대가 풀린 뒤 다시 키우면, 새 확대로 쳐야 한다")
    func zoomAfterInfoIsNew() {
        var tracking = ZoomTracking()
        tracking.settle(to: PhotoZoom(scale: 3))
        tracking.reset()
        #expect(tracking.zoom == PhotoZoom())
        #expect(pinch(&tracking, 2).beginsZoom)
    }

    @Test("벌리는 중에 정보가 열리면 그 벌리기는 끝날 때까지 무시해, 정보를 닫아도 원래 크기여야 한다")
    func pinchDuringInfoIsIgnored() {
        var tracking = ZoomTracking()
        _ = pinch(&tracking, 2)
        tracking.reset()
        // 정보가 열려 있는 동안 남은 손가락이 더 벌린다.
        #expect(pinch(&tracking, 2.5, canZoom: false) == .init())
        #expect(tracking.zoom == PhotoZoom())
        // 정보를 닫았는데 같은 손가락이 이어진다. 누적 배율 2.5배로 한 번에 커지지 않는다.
        #expect(pinch(&tracking, 2.6) == .init())
        #expect(pinch(&tracking, 2.6, ended: true) == .init())
        #expect(tracking.zoom == PhotoZoom())
        // 새로 벌리면 다시 받는다.
        #expect(pinch(&tracking, 1.5).beginsZoom)
        #expect(tracking.zoom.scale == 1.5)
    }

    @Test("끄는 중에 정보가 열리면 사진이 밀린 채 남지 않아야 한다")
    func panDuringInfoIsIgnored() {
        var tracking = ZoomTracking()
        tracking.settle(to: PhotoZoom(scale: 2))
        _ = tracking.pan(by: CGSize(width: 80, height: 0), velocity: nil, canZoom: true, content: content, container: container)
        #expect(tracking.zoom.offset.width == 80)
        tracking.reset()
        let step = tracking.pan(by: CGSize(width: 120, height: 0), velocity: .zero, canZoom: false, content: content, container: container)
        #expect(step == .init())
        #expect(tracking.zoom == PhotoZoom())
    }

    @Test("iOS의 닫기가 받지 않은 아래 끌기는, 빠르게 쓸었거나 충분히 내렸을 때만 놓으면서 닫아야 한다")
    func closesOnReleaseRule() {
        func closes(_ dx: CGFloat, _ dy: CGFloat, vx: CGFloat = 0, vy: CGFloat) -> Bool {
            PhotoZoom.closesOnRelease(translation: CGVector(dx: dx, dy: dy), velocity: CGVector(dx: vx, dy: vy))
        }
        // 짧고 빠른 쓸기
        #expect(closes(0, 60, vy: 1_500))
        // 비스듬히 충분히 내림(옆으로 120, 아래로 260)
        #expect(closes(120, 260, vx: 100, vy: 200))
        // 조금만 내렸다 천천히 놓음
        #expect(!closes(0, 60, vy: 100))
        // 내렸다가 위로 되돌리며 놓음
        #expect(!closes(0, 200, vy: -300))
        // 아래보다 옆으로 더 움직임
        #expect(!closes(300, 200, vx: 900, vy: 900))
        // 위로 쓸기
        #expect(!closes(0, -200, vy: -1_500))
    }

    @Test("한 손가락 동작 중에 둘째 손가락이 닿으면, 사진만 보일 때나 정보를 올리던 중이면 벌리기가 이기고 그 동작을 거둬야 한다")
    func secondFingerRule() {
        func rule(_ motion: PhotoZoom.OneFingerMotion?, holdsPage: Bool = false, hasImage: Bool = true, info: CGFloat = 0) -> PhotoZoom.SecondFinger {
            PhotoZoom.secondFinger(landedDuring: motion, holdsPage: holdsPage, hasImage: hasImage, infoProgress: info)
        }
        #expect(rule(.closing) == .init(zooms: true, undoes: .closing))
        #expect(rule(.movingPhoto) == .init(zooms: true, undoes: .movingPhoto))
        // 올리던 정보 때문에 조금 올라와 있어도 벌리기가 이긴다.
        #expect(rule(.liftingInfo, info: 0.2) == .init(zooms: true, undoes: .liftingInfo))
        #expect(rule(nil) == .init(zooms: true, undoes: nil))
        // 열려 있던 정보, 동영상 막대, 받지 못한 그림에서는 하던 동작을 그대로 둔다.
        #expect(rule(nil, info: 1) == .init(zooms: false, undoes: nil))
        #expect(rule(.closing, holdsPage: true) == .init(zooms: false, undoes: nil))
        #expect(rule(.liftingInfo, hasImage: false) == .init(zooms: false, undoes: nil))
    }
}
