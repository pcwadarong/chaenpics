import XCTest

/// 인물 탭에서 손가락으로 눌러야 보이는 것. 추천 규칙은 단위 테스트(`SimilarFacesTests`)가 본다.
@MainActor
final class PeopleUITests: AppUITestCase {
    /// 목데이터의 이름 없는 묶음(face-b-1, face-b-2)은 엄마와 닮았지만 지민과도 비슷해 미리 고르지 않는다.
    /// 시트 안에서 펼치고 돌아오고 장 수 확인으로 넘어가는 길과, 넣은 뒤 시트가 닫히고 되돌리기 알림이 뜨는 것을 본다.
    func testSimilarFacesFromPersonScreen() throws {
        app.launch()
        open("인물")
        let mom = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '엄마, '")).firstMatch
        XCTAssertTrue(mom.appears(within: 5))
        mom.tap()
        let review = app.buttons["닮은 얼굴 2개 확인"]
        XCTAssertTrue(review.appears(within: 5))
        capture("person-with-similar")
        review.tap()

        let cell = app.buttons["얼굴 1, 2개 묶음"]
        XCTAssertTrue(cell.appears(within: 5))
        XCTAssertEqual(cell.value as? String, "뺌")
        XCTAssertFalse(app.buttons["고른 얼굴은 엄마 맞아요"].isEnabled)
        capture("similar-unpicked")
        cell.tap()
        XCTAssertEqual(cell.value as? String, "고름")
        capture("similar-picked")

        // 왼쪽 아래의 수를 눌러 펼치고 하나를 뺀다.
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.9)).tap()
        let second = app.buttons["얼굴 2"]
        XCTAssertTrue(second.appears(within: 5))
        second.tap()
        capture("similar-expanded")
        app.buttons["닮은 얼굴로 돌아가기"].tap()
        XCTAssertEqual(cell.value as? String, "1개 고름")
        capture("similar-partial")

        // 아니에요는 시트 안의 알림으로 바로 되돌린다. 되돌린 얼굴은 누르기 전처럼 골라져 있다.
        app.buttons["고른 얼굴은 엄마 아니에요"].tap()
        XCTAssertFalse(cell.exists)
        let undo = app.buttons["되돌리기"].firstMatch
        XCTAssertTrue(app.staticTexts["1개를 아니라고 했어요"].appears(within: 5))
        capture("similar-rejected")
        undo.tap()
        XCTAssertTrue(cell.appears(within: 5))
        XCTAssertEqual(cell.value as? String, "1개 고름")

        app.buttons["고른 얼굴은 엄마 맞아요"].tap()
        let save = app.buttons["1장에 이름 붙이기"]
        XCTAssertTrue(save.appears(within: 5))
        capture("similar-confirm")
        save.tap()
        XCTAssertTrue(app.staticTexts["엄마 · 얼굴에 이름을 붙였어요"].appears(within: 5))
        // 남은 한 얼굴은 엄마와 여전히 닮아 이어서 추천한다.
        XCTAssertTrue(app.buttons["닮은 얼굴 1개 확인"].appears(within: 5))
        capture("person-after-adding")
    }
}
