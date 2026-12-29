import XCTest

/// 폴더 홈의 "지도" 칸에서 여는 사진 지도. 핀을 누르는 손짓과 돌아왔을 때의 범위는 실제 MapKit에서만 보여 화면 시험으로 본다.
final class MapUITests: AppUITestCase {
    /// 지도의 핀. 이름은 "태평로1가 · 서울, 사진 2,000장"이나 "사진 1장"이다.
    private var pins: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '사진 ' OR label CONTAINS ', 사진 '"))
    }

    /// 지금 보이는 핀의 이름과 자리. 범위가 그대로인지 견줄 때 쓴다.
    private func pinFrames() -> [String: CGRect] {
        Dictionary(pins.allElementsBoundByIndex.filter(\.exists).map { ($0.label, $0.frame) }) { first, _ in first }
    }

    /// 핀을 눌러 확대하다가 사진이 열리면 멈춘다. 열기 바로 전에 보이던 핀을 돌려준다.
    private func tapPinsUntilPhotoOpens(from origin: String = "지도") -> [String: CGRect] {
        var before: [String: CGRect] = [:]
        for _ in 0..<8 {
            // 확대가 끝나고 다시 묶을 때까지 기다린다.
            Thread.sleep(forTimeInterval: 1.5)
            before = pinFrames()
            guard let pin = pins.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) else { break }
            pin.tap()
            if app.navigationBars.buttons[origin].appears(within: 2) { return before }
        }
        XCTFail("핀을 눌러도 사진이 열리지 않았다")
        return before
    }

    /// 지도 위의 "→ 지도 범위 n장" 줄. 검색 지도의 장 수 줄과 같은 이름이다.
    private var rangeRow: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '사진 지도 범위 '")).firstMatch
    }

    /// 돌아온 뒤 핀이 같은 자리에 있는지. 범위나 확대가 바뀌면 핀이 다른 자리에 그려진다.
    private func assertSameRegion(as before: [String: CGRect], file: StaticString = #filePath, line: UInt = #line) {
        // 다시 읽고 다시 묶을 때까지 기다린다.
        Thread.sleep(forTimeInterval: 2)
        let after = pinFrames()
        XCTAssertFalse(before.isEmpty, file: file, line: line)
        XCTAssertEqual(Set(after.keys), Set(before.keys), "돌아온 뒤 핀이 바뀌었다", file: file, line: line)
        for (label, frame) in before {
            guard let now = after[label] else { continue }
            XCTAssertEqual(now.midX, frame.midX, accuracy: 2, label, file: file, line: line)
            XCTAssertEqual(now.midY, frame.midY, accuracy: 2, label, file: file, line: line)
        }
    }

    /// 지도 칸을 눌러 지도를 열고, 핀을 눌러 사진을 연 뒤 돌아오면 보던 범위와 확대가 그대로여야 한다.
    /// 같은 지도를 쓰는 검색 결과의 지도도 같아야 한다. 맨 위 "여행" 폴더가 없으면 지도와 즐겨찾기 두 칸만 남는다.
    func testMapFromHome() {
        app.launch()
        capture("home")
        let tile = app.buttons["지도, 42장"]
        XCTAssertTrue(tile.appears(within: 5))
        tile.tap()
        XCTAssertTrue(app.navigationBars["지도"].appears(within: 5))
        XCTAssertTrue(pins.firstMatch.appears(within: 10), "지도에 핀이 없다")
        XCTAssertTrue(rangeRow.appears(within: 5), "지도 범위 장 수가 없다")
        // 장 수 줄은 내비게이션 막대 아래, 지도 위에 있어 뒤로 버튼과 겹치지 않는다.
        XCTAssertGreaterThanOrEqual(rangeRow.frame.minY, app.navigationBars["지도"].frame.maxY)
        Thread.sleep(forTimeInterval: 1.5)
        capture("map")
        // 처음 범위에서 바꿔 둔다. 돌아와서 처음 범위로 다시 맞추면 핀 자리가 달라진다.
        app.maps.firstMatch.pinch(withScale: 1.6, velocity: 2)
        var before = tapPinsUntilPhotoOpens()
        capture("photo-from-map")
        back(to: "지도")
        assertSameRegion(as: before)
        capture("map-after-back")
        back(to: "폴더")

        open("검색")
        app.searchFields.firstMatch.typeText("제주")
        let mapView = app.buttons["지도"].firstMatch
        XCTAssertTrue(mapView.appears(within: 5))
        mapView.tap()
        XCTAssertTrue(pins.firstMatch.appears(within: 10), "검색 지도에 핀이 없다")
        before = tapPinsUntilPhotoOpens(from: "검색")
        back(to: "검색")
        assertSameRegion(as: before)
        // iOS 검색 막대는 켜져 있는 동안 뒤로 버튼을 숨긴다. 검색을 끄고 나서 뒤로 간다.
        let cancel = app.navigationBars.buttons.matching(NSPredicate(format: "label IN {'취소', 'Cancel', '닫기', 'Close'}")).firstMatch
        XCTAssertTrue(cancel.appears(within: 5))
        cancel.tap()
        app.navigationBars.buttons.firstMatch.tap()

        let travel = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '여행, 폴더'")).firstMatch
        XCTAssertTrue(travel.appears(within: 5))
        travel.press(forDuration: 1)
        // 메뉴가 다 열리기 전에 누르면 닿지 않는다. 화면을 찍는 동안 기다린다.
        capture("travel-menu")
        open("이름 바꾸기")
        let field = app.textFields["폴더 이름"]
        XCTAssertTrue(field.appears(within: 5))
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (field.value as? String)?.count ?? 0))
        field.typeText("다녀온 곳")
        app.buttons["바꾸기"].tap()
        XCTAssertTrue(field.disappears(within: 5))
        XCTAssertTrue(app.buttons["지도, 42장"].appears(within: 5))
        XCTAssertFalse(app.buttons["여행, 1개"].exists)
        app.swipeDown()
        Thread.sleep(forTimeInterval: 1)
        capture("home-without-travel")
    }

    /// 사진 1만 장에서 지도를 열고 끌고 확대할 때 멈추지 않아야 한다.
    /// 시뮬레이터는 `XCTHitchMetric`이 값을 남기지 않아(SelectDragUITests) 손짓마다 걸린 시간과 핀이 나오기까지의 시간을 잰다.
    /// XCUITest는 손짓을 보낸 뒤 앱이 쉴 때까지 기다리므로, 메인 스레드가 막히면 손짓 시간이 늘어난다.
    func testTenThousandPhotosPanAndZoom() {
        app.launchEnvironment["MOCK_EXTRA_PHOTOS"] = "10000"
        app.launch()
        let tile = app.buttons["지도, 10,042장"]
        XCTAssertTrue(tile.appears(within: 20))
        let opened = Date.now
        tile.tap()
        XCTAssertTrue(pins.firstMatch.appears(within: 20), "지도에 핀이 없다")
        let firstPins = Date.now.timeIntervalSince(opened)
        Thread.sleep(forTimeInterval: 1)
        capture("map-10000")
        // 파리 둘레의 2,000장은 한국과 너무 멀어 처음 범위에 담지 않는다. 장 수 줄이 그만큼 적어야 다른 곳에 사진이 더 있다는 것을 안다.
        XCTAssertTrue(rangeRow.appears(within: 5))
        XCTAssertNotEqual(rangeRow.label, "사진 지도 범위 10,042장")

        let map = app.maps.firstMatch
        XCTAssertTrue(map.exists)
        var times: [String: [Double]] = [:]
        func timed(_ name: String, _ gesture: () -> Void) {
            let start = Date.now
            gesture()
            times[name, default: []].append(Date.now.timeIntervalSince(start))
        }
        for _ in 0..<3 {
            timed("확대") { map.pinch(withScale: 3, velocity: 4) }
            timed("끌기") { map.swipeLeft(velocity: .slow) }
            timed("끌기") { map.swipeRight(velocity: .slow) }
            timed("축소") { map.pinch(withScale: 0.33, velocity: -4) }
        }
        // 움직인 뒤에도 바로 눌린다. 메인 스레드가 막혀 있으면 XCUITest가 앱이 쉴 때까지 기다려 이 시간이 늘어난다.
        let back = Date.now
        app.navigationBars.buttons["폴더"].tap()
        XCTAssertTrue(tile.appears(within: 5))
        let lookup = Date.now.timeIntervalSince(back)
        let summary = times.sorted { $0.key < $1.key }
            .map { "\($0.key) \($0.value.map { String(format: "%.2f", $0) }.joined(separator: "/"))s" }
            .joined(separator: ", ")
        print("MAP-10000 첫 핀 \(String(format: "%.2f", firstPins))s, \(summary), 뒤로 \(String(format: "%.2f", lookup))s")
        XCTAssertLessThan(firstPins, 5, "1만 장의 지도가 늦게 열렸다")
        XCTAssertLessThan(times.values.flatMap(\.self).max() ?? 0, 5, "손짓 하나가 5초를 넘겼다")
    }
}
