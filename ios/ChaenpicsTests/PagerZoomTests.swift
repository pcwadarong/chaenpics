import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

/// 크게 보는 화면들이 같이 쓰는 확대 손가락(`PagerZoom.image`). 자리 계산은 `PhotoZoomTests`가 본다.
/// 여기서는 화면마다 따로 쓰던 이음(자리 옮기기, 그림이 없을 때, 키울 수 없을 때)이 한곳에서 같게 도는지 본다.
@MainActor
struct PagerZoomTests {
    /// 세운 아이폰의 장(393×852pt)에 가로 4:3 그림.
    private let bounds = CGSize(width: 393, height: 852)
    private let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).image { _ in }

    private final class Box {
        var tracking = ZoomTracking()
        var steps: [ZoomTracking.Step] = []
    }

    private func zoom(_ box: Box, image: UIImage?, canBegin: Bool = true) -> PagerZoom {
        .image(
            image, tracking: Binding(get: { box.tracking }, set: { box.tracking = $0 }), canBegin: canBegin, reduceMotion: true,
            settled: { step, _, _ in box.steps.append(step) }
        )
    }

    @Test("장의 가운데를 두 번 누르면 가운데를 두고 키워야 한다. Pager가 준 왼쪽 위 기준 자리를 가운데 기준으로 바꾼다")
    func doubleTapAtCenterKeepsCenter() {
        let box = Box()
        zoom(box, image: image).doubleTap(CGPoint(x: bounds.width / 2, y: bounds.height / 2), bounds)
        #expect(box.tracking.zoom.isZoomed)
        #expect(box.tracking.zoom.offset == .zero)
        #expect(box.steps.first?.beginsZoom == true)
    }

    @Test("두 손가락으로 벌렸다 놓으면 놓은 자리로 멈추고, 그다음 일을 화면에 한 번 알려야 한다")
    func pinchSettlesOnce() {
        let box = Box()
        let center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        zoom(box, image: image).pinch(2, center, bounds, .moved)
        #expect(box.tracking.zoom.scale == 2)
        zoom(box, image: image).pinch(2, center, bounds, .ended)
        #expect(box.tracking.zoom.scale == 2)
        #expect(box.steps.compactMap(\.settled).count == 1)
    }

    @Test("그림을 아직 읽지 못했거나 키울 수 없을 때(넘기는 중, 정보가 열림)는 손가락이 확대를 바꾸지 않아야 한다")
    func ignoresWithoutImageOrWhenBlocked() {
        let box = Box()
        let center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        zoom(box, image: nil).doubleTap(center, bounds)
        zoom(box, image: nil).pinch(2, center, bounds, .moved)
        zoom(box, image: image, canBegin: false).doubleTap(center, bounds)
        zoom(box, image: image, canBegin: false).pinch(2, center, bounds, .moved)
        #expect(box.tracking.zoom == PhotoZoom())
        #expect(!zoom(box, image: image).isZoomed)
    }
}
