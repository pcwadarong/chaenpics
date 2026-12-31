import XCTest

/// 선택 막대의 "장소". 저장 규칙은 단위 테스트(`BatchPlaceTests`)가 보고, 여기서는 막대가 실제 폭에 들어오는지와 시트의 모양을 본다.
@MainActor
final class BatchPlaceUITests: AppUITestCase {
    /// 막대의 윗줄 버튼이 화면 안에 다 들어와 누를 수 있어야 한다. 인물 화면은 "이 사람이 아니에요"까지 있어 가장 빽빽하다.
    private func assertBarFits(_ labels: [String], file: StaticString = #filePath, line: UInt = #line) {
        for label in labels {
            let button = app.buttons[label].firstMatch
            XCTAssertTrue(button.appears(within: 5), label, file: file, line: line)
            XCTAssertTrue(app.frame.contains(button.frame), "\(label) 잘림 \(button.frame)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(button.frame.width, 40, label, file: file, line: line)
        }
    }

    func testPlaceButtonFitsPersonBar() throws {
        app.launch()
        open("인물")
        let mom = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '엄마, '")).firstMatch
        XCTAssertTrue(mom.appears(within: 5))
        mom.tap()
        let select = app.buttons["선택"].firstMatch
        XCTAssertTrue(select.appears(within: 5))
        select.tap()
        photoButtons.firstMatch.tap()
        assertBarFits(["고른 사진은 엄마 아니에요", "고른 사진 날짜와 시간", "고른 사진 장소", "날짜별에서 보기"])
        let summary = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '1장 선택'")).firstMatch
        XCTAssertTrue(summary.exists)
        capture("person-bar")
    }

    /// 필름 한 장을 골라 같은 날 사진의 장소를 넣는다. 고르기만 하면 확인 막대가 나오고, 넣으면 고르기가 끝난다.
    func testPlaceSheetFromFolder() throws {
        app.launch()
        openWidgetLink("chaenpics://photo/photo-42?from=folder:folder-jeju-day1")
        back(to: "1일차")
        let select = app.buttons["선택"].firstMatch
        XCTAssertTrue(select.appears(within: 5))
        select.tap()
        let film = photoButtons.matching(NSPredicate(format: "label BEGINSWITH '필름 사진'")).firstMatch
        XCTAssertTrue(film.appears(within: 5))
        film.tap()
        assertBarFits(["고른 사진 날짜와 시간", "고른 사진 장소", "날짜별에서 보기"])
        capture("folder-bar")

        app.buttons["고른 사진 장소"].tap()
        XCTAssertTrue(app.staticTexts["1장 장소 넣기"].appears(within: 5))
        let row = app.buttons.matching(NSPredicate(format: "label ENDSWITH '찍은 사진의 장소'")).firstMatch
        XCTAssertTrue(row.appears(within: 5))
        XCTAssertTrue(app.buttons["이 위치 쓰기"].exists)
        capture("place-sheet")

        row.tap()
        let confirm = app.buttons["1장 이 장소 넣기"]
        XCTAssertTrue(confirm.appears(within: 5))
        // 지도가 권한 장소로 옮겨 가 멈춘 뒤에도 고른 장소가 그대로여야 한다.
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(confirm.exists)
        capture("place-sheet-picked")
        confirm.tap()
        XCTAssertTrue(app.buttons["선택"].firstMatch.appears(within: 5))
        capture("folder-after")
    }

    /// 설정의 집 고르기는 검색과 지도를 함께 쓰게 된 뒤에도 그대로여야 한다.
    func testHomeSheetUnchanged() throws {
        app.launch()
        open("설정")
        let home = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '집'")).firstMatch
        XCTAssertTrue(home.appears(within: 5))
        home.tap()
        XCTAssertTrue(app.buttons["이 위치로 정하기"].appears(within: 5))
        XCTAssertTrue(app.buttons["찾기"].exists)
        capture("home-sheet")
    }
}
