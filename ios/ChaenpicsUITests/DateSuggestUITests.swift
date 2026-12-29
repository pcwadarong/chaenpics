import XCTest

/// 날짜를 짐작한 사진의 날짜 바꾸기 시트에 "이때쯤인가요?"가 뜨는지. 어떤 시기를 고르는지는 `DateSuggesterTests`가 본다.
/// 목데이터의 필름 스캔(2026.03.18, 날짜를 고치지 않음)에 나온 사람이 휴대폰 사진 한 장(2026.11.15)에만 있다.
final class DateSuggestUITests: AppUITestCase {
    /// 추천을 누르면 달력만 그 날로 바뀌고 저장은 하지 않으며, 근거 사진을 크게 볼 수 있어야 한다.
    func testSuggestionFillsCalendarOnly() {
        let suggestion = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '2026.11.15' AND NOT label ENDSWITH '크게 보기'")).firstMatch
        // 같은 날 찍은 필름 스캔이 둘이다. 사람이 나오지 않은 쪽은 근거가 없어 칸이 없다.
        for index in 0..<2 {
            openDateSheet(ofScan: index)
            if suggestion.appears(within: 5) { break }
            capture("date-sheet-without-suggestion")
            XCTAssertFalse(app.staticTexts["이때쯤인가요?"].exists)
            app.terminate()
        }
        capture("date-sheet")

        assertText("이때쯤인가요?")
        XCTAssertTrue(suggestion.label.contains("같은 사람"), suggestion.label)
        XCTAssertFalse(app.buttons["이 날짜로 바꾸기"].isEnabled)
        suggestion.tap()
        XCTAssertTrue(app.buttons["이 날짜로 바꾸기"].isEnabled)
        XCTAssertTrue(suggestion.isSelected)
        capture("suggestion-picked")

        open("2026.11.15 일 사진 크게 보기")
        XCTAssertTrue(app.staticTexts["사진 1장 중 1번째"].appears(within: 5))
        Thread.sleep(forTimeInterval: 0.5)
        capture("evidence-viewer")
        app.buttons["닫기"].firstMatch.tap()
        // 크게 본 뒤에도 시트와 고른 날이 그대로다.
        XCTAssertTrue(app.buttons["이 날짜로 바꾸기"].appears(within: 5))
        XCTAssertTrue(app.buttons["이 날짜로 바꾸기"].isEnabled)
    }

    private func openDateSheet(ofScan index: Int) {
        app.launch()
        open("간직, 6장")
        let scan = photoButtons.matching(NSPredicate(format: "label BEGINSWITH '필름 사진, 2026.03.18'")).element(boundBy: index)
        XCTAssertTrue(scan.appears(within: 5))
        scan.tap()
        open("정보 보기")
        let info = app.scrollViews["사진 화면"]
        let change = app.buttons["날짜 바꾸기"]
        for _ in 0..<6 where !change.isHittable { info.swipeUp() }
        change.tap()
        XCTAssertTrue(app.buttons["이 날짜로 바꾸기"].appears(within: 5))
    }
}
