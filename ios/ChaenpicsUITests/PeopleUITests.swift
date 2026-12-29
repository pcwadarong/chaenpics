import XCTest

/// 인물 탭에서 손가락으로 눌러야 보이는 것. 추천 규칙은 단위 테스트(`SimilarFacesTests`)가 본다.
@MainActor
final class PeopleUITests: AppUITestCase {
    /// 목데이터의 이름 없는 묶음(face-b-1, face-b-2)은 엄마와 닮았지만 지민과도 비슷해 미리 고르지 않는다.
    /// 묶음을 겹치지 않고 얼굴마다 한 칸으로 펼친다. 크게 보기에서 고르고 넘기고 닫는 길과,
    /// 장 수 확인으로 넘어가 넣은 뒤 시트가 닫히고 되돌리기 알림이 뜨는 것을 본다.
    func testSimilarFacesFromPersonScreen() throws {
        app.launch()
        open("인물")
        let mom = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '엄마, '")).firstMatch
        XCTAssertTrue(mom.appears(within: 5))
        mom.tap()
        let review = app.buttons["닮은 얼굴 2개 확인"]
        XCTAssertTrue(review.appears(within: 5))
        review.tap()

        let first = app.buttons["얼굴 1"]
        let second = app.buttons["얼굴 2"]
        XCTAssertTrue(first.appears(within: 5))
        XCTAssertTrue(second.exists)
        XCTAssertEqual(first.value as? String, "뺌")
        XCTAssertEqual(second.value as? String, "뺌")
        XCTAssertFalse(app.buttons["고른 얼굴은 엄마 맞아요"].isEnabled)
        first.tap()
        XCTAssertEqual(first.value as? String, "고름")
        XCTAssertEqual(second.value as? String, "뺌")
        capture("similar-flat")

        // 왼쪽 아래 표시로 크게 본다. 고른 것은 그대로 보이고, 넘겨서 다음 얼굴은 빠진 채다.
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.9)).tap()
        let pick = app.buttons["넣을 얼굴"]
        XCTAssertTrue(pick.appears(within: 5))
        XCTAssertEqual(pick.value as? String, "고름")
        XCTAssertTrue(app.staticTexts["얼굴 2개 중 1번째"].exists)
        capture("similar-viewer")
        app.swipeLeft()
        XCTAssertTrue(app.staticTexts["얼굴 2개 중 2번째"].appears(within: 5))
        XCTAssertEqual(pick.value as? String, "뺌")
        pick.tap()
        XCTAssertEqual(pick.value as? String, "고름")
        capture("similar-viewer-second")
        pick.tap()
        XCTAssertEqual(pick.value as? String, "뺌")
        app.buttons["닫기"].firstMatch.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !pick.exists })
        XCTAssertEqual(first.value as? String, "고름")
        XCTAssertEqual(second.value as? String, "뺌")
        capture("similar-after-viewer")

        // 아니에요는 시트 안의 알림으로 바로 되돌린다. 되돌린 얼굴은 누르기 전처럼 골라져 있다.
        app.buttons["고른 얼굴은 엄마 아니에요"].tap()
        XCTAssertTrue(app.staticTexts["1개를 아니라고 했어요"].appears(within: 5))
        XCTAssertFalse(second.exists)
        XCTAssertEqual(first.value as? String, "뺌")
        capture("similar-rejected")
        app.buttons["되돌리기"].firstMatch.tap()
        XCTAssertTrue(second.appears(within: 5))
        XCTAssertEqual(first.value as? String, "고름")

        app.buttons["고른 얼굴은 엄마 맞아요"].tap()
        let save = app.buttons["1장에 이름 붙이기"]
        XCTAssertTrue(save.appears(within: 5))
        save.tap()
        XCTAssertTrue(app.staticTexts["엄마 · 얼굴에 이름을 붙였어요"].appears(within: 5))
        // 남은 한 얼굴은 엄마와 여전히 닮아 이어서 추천한다.
        XCTAssertTrue(app.buttons["닮은 얼굴 1개 확인"].appears(within: 5))
    }

    /// "이 얼굴 누구예요?" 카드의 한 줄에서도 크게 본다. 첫 얼굴(face-a-1)의 사진에는 엄마 얼굴도 있어
    /// 표시가 묻는 얼굴(오른쪽)에만 있는지 스크린샷으로 본다. 크게 보기에서 뺀 것이 카드에 남는다.
    func testFaceViewerFromUnknownFaceCard() throws {
        app.launch()
        open("인물")
        let first = app.buttons["얼굴 1"]
        XCTAssertTrue(first.appears(within: 5))
        XCTAssertEqual(first.value as? String, "고름")
        capture("card-strip")
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.9)).tap()
        let pick = app.buttons["이름을 붙일 얼굴"]
        XCTAssertTrue(pick.appears(within: 5))
        capture("card-viewer-two-faces")
        pick.tap()
        XCTAssertEqual(pick.value as? String, "뺌")
        app.buttons["닫기"].firstMatch.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !pick.exists })
        XCTAssertEqual(first.value as? String, "뺌")
        // 칸 가운데를 누르면 크게 보지 않고 고른다.
        first.tap()
        XCTAssertEqual(first.value as? String, "고름")
        XCTAssertFalse(pick.exists)
    }
}
