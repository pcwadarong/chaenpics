import XCTest

/// 고른 사진을 다른 사진의 날짜로 맞추기. 그리드가 실제로 그려지고 시트가 닫힌 뒤 보던 달에 남는지는 화면에서만 볼 수 있다.
/// 장 수와 날짜 계산은 `MatchDateTests`가 본다.
final class MatchDateUITests: AppUITestCase {
    private func photos(on day: String) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", day))
    }

    /// 날짜별의 달 보기에서 두 장을 골라 같은 달 다른 날의 사진으로 맞췄을 때, 날짜가 바뀌고 보던 달에 남아 다음 사진을 고를 수 있어야 한다.
    func testMatchesPickedPhotosToReferenceDay() {
        app.launch()
        open("날짜별")
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "월")).firstMatch.tap()
        let moving = photos(on: "2026.12.18")
        XCTAssertTrue(moving.firstMatch.appears(within: 5))
        XCTAssertEqual(moving.count, 2)

        open("선택")
        moving.element(boundBy: 0).tap()
        moving.element(boundBy: 1).tap()
        open("고른 사진 날짜와 시간")
        XCTAssertTrue(app.buttons["다른 사진 날짜로 맞추기"].appears(within: 5))
        capture("date-sheet")

        open("다른 사진 날짜로 맞추기")
        assertText("기준 사진 고르기")
        // 기준을 누르기 전에는 확인 버튼이 없다.
        XCTAssertFalse(app.buttons["2장 날짜 바꾸기"].exists)
        XCTAssertTrue(photos(on: "2026.12.17").firstMatch.appears(within: 5))
        capture("reference-grid")
        // 고른 사진이 든 12.18부터 열린다. 12.03은 더 아래라 쓸어 올려 찾는다.
        let reference = photos(on: "2026.12.03").firstMatch
        for _ in 0..<6 where !reference.isHittable { app.swipeUp() }
        XCTAssertTrue(reference.isHittable)

        reference.tap()
        assertText("고른 사진 2장을 2026.12.03으로 바꿔요. 시각은 사진마다 그대로예요")
        capture("reference-confirm")
        // 누른 기준 사진은 고른 체크와 다른 "기준" 이름표로 남는다.
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "기준 사진, ", "2026.12.03")).firstMatch.exists)
        open("2장 날짜 바꾸기")
        assertText("사진 2장을 2026.12.03으로 바꿨어요")

        // 시트가 닫히고 보던 달에 남는다. 옮긴 사진은 12.18에서 빠진다. 어느 날로 갔는지는 단위 시험이 본다.
        XCTAssertTrue(app.buttons["다른 사진 날짜로 맞추기"].disappears(within: 5))
        Thread.sleep(forTimeInterval: 0.5)
        capture("after-save")
        XCTAssertTrue(app.staticTexts["2026.12"].exists)
        XCTAssertTrue(waitUntil(timeout: 5) { photos(on: "2026.12.18").count == 0 })

        // 이어서 다음 사진을 고를 수 있다.
        open("선택")
        photos(on: "2026.12.17").firstMatch.tap()
        XCTAssertTrue(app.buttons["고른 사진 날짜와 시간"].appears(within: 5))
    }
}
