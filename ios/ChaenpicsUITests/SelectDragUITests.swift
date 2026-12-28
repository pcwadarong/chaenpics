import XCTest

/// 꾹 누른 손가락을 떼지 않고 끌어 고르는 손짓. 손가락을 언제 떼는지는 단위 시험으로 만들 수 없어 `TouchSynthesis`로 보낸다.
final class SelectDragUITests: AppUITestCase {
    /// 고른 장 수. 선택 막대의 "12장 선택 · 21.6MB"에서 읽는다.
    private var selectedCount: Int? {
        let summary = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '장 선택'")).firstMatch
        guard summary.exists else { return nil }
        return Int(summary.label.prefix { $0.isNumber || $0 == "," }.filter(\.isNumber))
    }

    /// 날짜별을 해 보기로 연다. 세그먼트 칸은 버튼이 아니라 이름으로 찾는다.
    private func showYear() {
        open("날짜별, 연·월·주·달력")
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "연")).firstMatch.tap()
    }

    /// 사진 1만 장의 해 보기에서 꾹 눌러 아래 끝까지 끌고 머물렀을 때, 지나간 칸이 골라지고 저절로 스크롤하며 더 골라져야 한다.
    /// 끊김은 스크롤한 거리로 본다. 저절로 스크롤은 프레임마다 지난 시간만큼(한 번에 0.05초까지) 가서, 프레임이 밀리면 덜 간다.
    /// 시뮬레이터는 `XCTHitchMetric`이 값을 남기지 않아(2026-12-29, Xcode 26.6) 쓰지 않는다.
    func testPressDragAutoScrollsTenThousandPhotos() {
        app.launchEnvironment["MOCK_EXTRA_PHOTOS"] = "10000"
        app.launch()
        showYear()
        XCTAssertTrue(photoButtons.firstMatch.appears(within: 15), "해 보기에 사진이 없다")
        let first = photoButtons.allElementsBoundByIndex.first(where: \.isHittable)
        let start = CGPoint(x: first?.frame.midX ?? 60, y: first?.frame.midY ?? 400)
        let rowHeight = (first?.frame.height ?? 130) + 2
        // 선택 막대 위. 보이는 영역 밖이라 가장 빠르게 스크롤한다.
        let bottom = CGPoint(x: start.x + app.frame.width / 3, y: app.frame.height * 0.9)
        let hold = 3.0

        // 0.8초 꾹 누르고, 0.6초 동안 아래로 끌고, 끝에서 3초 머문 뒤 뗀다.
        let path: [(point: CGPoint, time: Double)] = [(start, 0), (start, 0.8)]
            + (1...12).map { step in
                let t = Double(step) / 12
                return (CGPoint(x: start.x + (bottom.x - start.x) * t, y: start.y + (bottom.y - start.y) * t), 0.8 + 0.6 * t)
            }
            + [(bottom, 1.4 + hold)]
        XCTAssertTrue(TouchSynthesis.perform([.init(moves: path, liftAt: 1.5 + hold)]), "터치를 보내지 못했다")
        XCTAssertTrue(waitUntil(timeout: 5) { (selectedCount ?? 0) > 0 }, "꾹 눌러 끌었는데 고르지 않았다")
        let count = selectedCount ?? 0
        // 머무는 동안 가장 빠르게(초당 1400pt) 끊김 없이 갔을 때 지나는 줄. 끌어 내려온 화면 하나 분은 빼고 센다.
        let fullSpeedRows = 1_400 * hold / rowHeight
        print("SELECT-DRAG selected \(count), full-speed rows \(Int(fullSpeedRows))")
        XCTAssertGreaterThan(Double(count), fullSpeedRows * 3 * 0.8, "저절로 스크롤이 끊겨 가장 빠를 때의 80%도 가지 못했다")
    }

    /// 꾹 누르기 전에 움직이면 고르지 않고 스크롤만 해야 한다.
    func testMoveBeforePressScrolls() {
        app.launch()
        showYear()
        let first = photoButtons.firstMatch
        XCTAssertTrue(first.appears(within: 5))
        let top = first.frame.minY
        let start = CGPoint(x: first.frame.midX, y: app.frame.height * 0.7)
        let path: [(point: CGPoint, time: Double)] = (0...6).map { (CGPoint(x: start.x, y: start.y - CGFloat($0) * 30), Double($0) * 0.05) }
            + [(CGPoint(x: start.x, y: start.y - 180), 1.2)]
        XCTAssertTrue(TouchSynthesis.perform([.init(moves: path, liftAt: 1.2)]), "터치를 보내지 못했다")
        XCTAssertTrue(waitUntil(timeout: 3) { !first.exists || first.frame.minY < top - 50 }, "스크롤되지 않았다")
        XCTAssertNil(selectedCount, "움직인 뒤 머문 손가락이 고르기를 시작했다")
    }
}
