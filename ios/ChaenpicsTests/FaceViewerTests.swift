import CoreGraphics
import Testing
@testable import Chaenpics

/// 얼굴을 크게 볼 때 어느 얼굴에 표시를 두는지(`FaceViewer.markFrame`)와, 보는 중에 추천이 바뀌면 어느 얼굴로 옮기는지.
@MainActor
struct FaceViewerTests {
    /// 400×300 자리에 가로 4:3 사진이 꼭 맞는다. 사진 한 장에 얼굴이 둘이다(목데이터 photo-28처럼 왼쪽 0.3, 오른쪽 0.6).
    private let bounds = CGSize(width: 400, height: 300)
    private let fitted = CGSize(width: 400, height: 300)
    private let left = FaceBox(x: 0.3, y: 0.2, width: 0.2, height: 0.2)
    private let right = FaceBox(x: 0.6, y: 0.2, width: 0.2, height: 0.2)

    private func faceRect(_ box: FaceBox) -> CGRect {
        CGRect(x: box.x * fitted.width, y: box.y * fitted.height, width: box.width * fitted.width, height: box.height * fitted.height)
    }

    @Test func marksOnlyTheChosenFaceAndLeavesItUncovered() {
        let mark = FaceViewer.markFrame(of: right, fitted: fitted, bounds: bounds, zoom: PhotoZoom())
        let face = faceRect(right)
        // 선은 얼굴 상자 바깥에 있다. 안쪽 가장자리가 얼굴에 닿지 않는다.
        let inner = mark.insetBy(dx: Theme.Shape.faceOutline, dy: Theme.Shape.faceOutline)
        #expect(inner.contains(face))
        #expect(inner != face)
        // 같은 사진의 다른 얼굴은 표시 안에 들지 않는다.
        #expect(!mark.intersects(faceRect(left)))
    }

    @Test func markFollowsZoom() {
        let zoom = PhotoZoom(scale: 2, offset: CGSize(width: -100, height: 20))
        let mark = FaceViewer.markFrame(of: right, fitted: fitted, bounds: bounds, zoom: zoom)
        // 얼굴 가운데(280, 90)는 화면 가운데(200, 150)에서 (80, -60). 2배로 키우고 옮기면 (200+160-100, 150-120+20).
        #expect(abs(mark.midX - 260) < 0.001)
        #expect(abs(mark.midY - 50) < 0.001)
        let gap = 2 * (3 + Theme.Shape.faceOutline)
        #expect(abs(mark.width - (80 * 2 + gap)) < 0.001)
        #expect(abs(mark.height - (60 * 2 + gap)) < 0.001)
    }

    @Test func keepsShownFaceWhenItStays() {
        #expect(FaceViewer.face(following: "b", from: ["a", "b", "c"], to: ["b", "c"]) == "b")
    }

    /// 보던 얼굴이 빠지면 같은 자리의 얼굴로 간다. 뒤로 밀려난 얼굴이 아니라 그 자리에 새로 온 얼굴이다.
    @Test func movesToSamePlaceWhenShownFaceLeaves() {
        #expect(FaceViewer.face(following: "b", from: ["a", "b", "c"], to: ["a", "c"]) == "c")
        #expect(FaceViewer.face(following: "c", from: ["a", "b", "c"], to: ["a", "b"]) == "b")
        #expect(FaceViewer.face(following: "c", from: ["a", "b", "c"], to: []) == nil)
    }
}
