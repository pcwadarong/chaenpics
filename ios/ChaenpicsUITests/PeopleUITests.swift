import XCTest

/// 인물 탭에서 손가락으로 눌러야 보이는 것. 추천 규칙은 단위 테스트(`SimilarFacesTests`)가 본다.
@MainActor
final class PeopleUITests: AppUITestCase {
    /// 목데이터의 이름 없는 묶음(face-b-1, face-b-2)은 엄마와 닮았지만 지민과도 비슷해 미리 고르지 않는다.
    /// 묶음을 겹치지 않고 얼굴마다 한 칸으로 펼친다. 크게 보기에서 고르고 넘기고 닫는 길과,
    /// 장 수가 적힌 버튼으로 넣은 뒤 시트가 닫히고 되돌리기 알림이 뜨는 것을 본다.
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
        XCTAssertFalse(app.buttons["사진 0장에 엄마 이름 붙이기"].isEnabled)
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

        // 장 수가 적힌 버튼을 누르는 것이 장 수 확인이다. 화면이 한 번 더 바뀌지 않는다.
        app.buttons["사진 1장에 엄마 이름 붙이기"].tap()
        XCTAssertTrue(app.staticTexts["엄마 · 얼굴에 이름을 붙였어요"].appears(within: 5))
        // 남은 한 얼굴은 엄마와 여전히 닮아 이어서 추천한다.
        XCTAssertTrue(app.buttons["닮은 얼굴 1개 확인"].appears(within: 5))
    }

    /// "이 얼굴 누구예요?" 카드에서는 얼굴을 보기만 한다. 누르면 크게 보고 고르는 버튼은 없다.
    /// 첫 얼굴(face-a-1)의 사진에는 엄마 얼굴도 있어 표시가 묻는 얼굴(오른쪽)에만 있는지 스크린샷으로 본다.
    /// "기존 인물"에서 사람을 고르면 장 수를 확인받는 자리에서 얼굴을 고르고, 장 수가 적힌 버튼으로 붙인다.
    func testNamingPicksFacesAtConfirmation() throws {
        app.launch()
        open("인물")
        let strip = app.buttons["얼굴 1 크게 보기"]
        XCTAssertTrue(strip.appears(within: 5))
        capture("card")
        strip.tap()
        XCTAssertTrue(app.staticTexts["얼굴 4개 중 1번째"].appears(within: 5))
        XCTAssertFalse(app.buttons["이름을 붙일 얼굴"].exists)
        capture("card-viewer-two-faces")
        app.buttons["닫기"].firstMatch.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !app.staticTexts["얼굴 4개 중 1번째"].exists })

        app.buttons["기존 인물"].tap()
        let jimin = app.buttons["지민"]
        XCTAssertTrue(jimin.appears(within: 5))
        jimin.tap()
        let second = app.buttons["얼굴 2"]
        XCTAssertTrue(second.appears(within: 5))
        XCTAssertEqual(second.value as? String, "고름")
        second.tap()
        XCTAssertEqual(second.value as? String, "뺌")
        let save = app.buttons["사진 3장에 지민 이름 붙이기"]
        XCTAssertTrue(save.appears(within: 5))
        capture("naming-picks")

        // 고르는 자리에서는 크게 보기에서도 고를 수 있다.
        app.buttons["얼굴 1"].coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.9)).tap()
        let pick = app.buttons["이름을 붙일 얼굴"]
        XCTAssertTrue(pick.appears(within: 5))
        XCTAssertEqual(pick.value as? String, "고름")
        capture("naming-viewer")
        app.buttons["닫기"].firstMatch.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !pick.exists })

        // 칸을 길게 눌러도 크게 본다. 손을 뗄 때 고르기가 바뀌지 않는다.
        second.press(forDuration: 0.8)
        XCTAssertTrue(pick.appears(within: 5))
        XCTAssertEqual(pick.value as? String, "뺌")
        app.buttons["닫기"].firstMatch.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !pick.exists })
        XCTAssertEqual(second.value as? String, "뺌")
        XCTAssertEqual(app.buttons["얼굴 1"].value as? String, "고름")

        // 칸 위에서 끌어 올려도 고르거나 열지 않는다.
        second.swipeUp()
        XCTAssertFalse(pick.exists)
        XCTAssertEqual(second.value as? String, "뺌")
        XCTAssertTrue(save.exists)

        save.tap()
        XCTAssertTrue(app.staticTexts["지민 · 얼굴에 이름을 붙였어요"].appears(within: 5))
        // 뺀 얼굴이 바로 다음 카드로 온다.
        XCTAssertTrue(app.staticTexts["사진 1장"].appears(within: 5))
    }
}
