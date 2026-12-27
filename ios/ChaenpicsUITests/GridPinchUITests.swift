import XCTest

/// 사진 앱처럼 둘째 손가락이 닿은 때부터 확대가 이기는지. 손가락이 하나씩 닿는 손짓은 `TouchSynthesis`로 만든다.
final class GridPinchUITests: AppUITestCase {
    /// 한 손가락으로 스크롤하던 중에 둘째 손가락이 닿으면 목록이 그 자리에 멈추고, 손가락 하나를 먼저 떼고 남은 손가락을 움직여도 흐르지 않아야 한다
    func testSecondFingerStopsScroll() {
        // 한 줄에 한 장이면 받은 편지함 열 장으로도 화면 여러 개를 스크롤하고, 벌려도 단계가 바뀌지 않아 목록이 움직인 만큼만 잰다.
        app.launchEnvironment["CHAENPICS_GRID_COLUMNS"] = "1"
        app.launch()
        openInbox()
        let photo = app.buttons["사진, 2026.12.18"]
        XCTAssertTrue(photo.appears(within: 5))
        let top = photo.frame.minY
        let (x, y) = (app.frame.midX, app.frame.midY)
        // 첫 손가락이 0.3초 동안 30pt 위로 끈다. 스크롤 pan은 그 사이에 시작한다.
        let scroll: [(point: CGPoint, time: Double)] = [
            (CGPoint(x: x - 40, y: y), 0),
            (CGPoint(x: x - 40, y: y - 10), 0.1),
            (CGPoint(x: x - 40, y: y - 20), 0.2),
            (CGPoint(x: x - 40, y: y - 30), 0.3),
        ]

        /// 손짓 하나를 보내고 사진이 움직인 거리를 잰 뒤 맨 위로 되돌린다.
        func moved(_ fingers: [TouchSynthesis.Finger], _ name: String) -> CGFloat {
            XCTAssertTrue(TouchSynthesis.perform(fingers), "터치를 보내지 못했다")
            Thread.sleep(forTimeInterval: 1)
            let distance = photo.frame.minY - top
            print("GRID-PINCH \(name): \(distance)")
            for _ in 0..<3 where abs(photo.frame.minY - top) > 0.5 { app.swipeDown() }
            XCTAssertTrue(waitUntil(timeout: 3) { abs(photo.frame.minY - top) < 0.5 }, "맨 위로 돌아오지 않았다")
            return distance
        }

        // 한 손가락만: 끈 만큼(스크롤 문턱을 빼고) 움직인다.
        let alone = moved([.init(moves: scroll + [(CGPoint(x: x - 40, y: y - 30), 0.9)], liftAt: 0.9)], "one finger")
        XCTAssertLessThan(alone, -5, "한 손가락 스크롤이 되지 않았다")

        // 끄는 중에 둘째 손가락이 비스듬히 아래에 닿고, 두 손가락의 가운데를 그대로 둔 채 벌린다.
        let second = CGPoint(x: x + 40, y: y + 80)
        let pinched = moved([
            .init(moves: scroll + [(CGPoint(x: x - 40, y: y - 30), 0.35), (CGPoint(x: x - 60, y: y - 60), 0.85)], liftAt: 0.9),
            .init(moves: [(second, 0.3), (second, 0.35), (CGPoint(x: x + 60, y: y + 110), 0.85)], liftAt: 0.9),
        ], "second finger")

        // 둘째 손가락이 닿은 뒤 두 손가락이 함께 40pt 위로 가다가 벌린다. 사이가 그대로인 동안 스크롤이 손가락을 따르는지 본다.
        let together = moved([
            .init(moves: scroll + [(CGPoint(x: x - 40, y: y - 30), 0.35), (CGPoint(x: x - 40, y: y - 70), 0.65), (CGPoint(x: x - 60, y: y - 100), 0.95)], liftAt: 1.0),
            .init(moves: [(second, 0.3), (second, 0.35), (CGPoint(x: x + 40, y: y + 40), 0.65), (CGPoint(x: x + 60, y: y + 70), 0.95)], liftAt: 1.0),
        ], "move together")

        // 둘째 손가락을 먼저 떼고 남은 손가락을 60pt 더 끈다.
        let lifted = moved([
            .init(
                moves: scroll + [
                    (CGPoint(x: x - 40, y: y - 30), 0.35), (CGPoint(x: x - 60, y: y - 60), 0.6),
                    (CGPoint(x: x - 60, y: y - 60), 0.75), (CGPoint(x: x - 60, y: y - 90), 0.9), (CGPoint(x: x - 60, y: y - 120), 1.05),
                    (CGPoint(x: x - 60, y: y - 120), 1.5),
                ],
                liftAt: 1.5
            ),
            .init(moves: [(second, 0.3), (second, 0.35), (CGPoint(x: x + 60, y: y + 110), 0.6)], liftAt: 0.65),
        ], "lift one")

        XCTAssertEqual(pinched, alone, accuracy: 3, "둘째 손가락이 닿은 뒤에도 목록이 움직였다")
        XCTAssertEqual(together, alone, accuracy: 3, "두 손가락이 함께 움직이자 목록이 따라갔다")
        XCTAssertEqual(lifted, alone, accuracy: 3, "손가락 하나를 뗀 뒤 남은 손가락이 목록을 움직였다")
        XCTAssertTrue(app.buttons["선택"].exists, "벌리다 사진이 열렸다")
    }

    /// 손가락이 0.05초 차이로 닿아 세 배로 벌리면 한 줄에 한 장이 되어야 한다
    func testStaggeredFingersZoom() {
        app.launch()
        openInbox()
        let photo = app.buttons["사진, 2026.12.18"]
        XCTAssertTrue(photo.appears(within: 5))
        let width = photo.frame.width
        let (x, y) = (app.frame.midX, app.frame.midY)
        XCTAssertTrue(TouchSynthesis.perform([
            .init(moves: [(CGPoint(x: x - 30, y: y), 0), (CGPoint(x: x - 30, y: y), 0.1), (CGPoint(x: x - 90, y: y), 0.6)], liftAt: 0.65),
            .init(moves: [(CGPoint(x: x + 30, y: y), 0.05), (CGPoint(x: x + 30, y: y), 0.1), (CGPoint(x: x + 90, y: y), 0.6)], liftAt: 0.65),
        ]))
        Thread.sleep(forTimeInterval: 1)
        print("GRID-PINCH staggered width: \(width) -> \(photo.frame.width)")
        XCTAssertGreaterThan(photo.frame.width, width * 2.5, "벌려도 한 줄에 한 장이 되지 않았다")
    }
}
