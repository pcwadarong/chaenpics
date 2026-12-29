import XCTest

/// 사진 정보에서 그 사진의 얼굴에 이름을 붙이고 떼는 길. 목데이터의 photo-28에는 엄마 얼굴(왼쪽)과 이름 없는 얼굴(오른쪽)이 있다.
/// 폴더 탭에서 연 사진 화면이라, 인물 탭이 아닌 곳에서도 되돌리기 알림이 뜨는지 함께 본다.
@MainActor
final class PhotoFacesUITests: AppUITestCase {
    private func openJejuPhotoInfo() {
        app.launch()
        open("여행, 폴더 3 · 27장")
        open("2026.10 제주, 10.01–10.04, 27장")
        open("사진, 2026.10.01 · 서울")
        open("정보 보기")
        assertText("정보")
    }

    func testNamesFaceFromPhotoInfo() throws {
        openJejuPhotoInfo()
        let unnamed = app.buttons["이름 없는 얼굴"]
        scrollTo(unnamed)
        XCTAssertTrue(app.buttons["엄마 얼굴"].exists)
        // 얼굴 칸에 이름으로 나온 사람은 태그 칩에 다시 두지 않는다.
        XCTAssertFalse(app.buttons["엄마"].exists)
        capture("info-faces")

        unnamed.tap()
        XCTAssertTrue(app.staticTexts["이 얼굴 누구예요?"].appears(within: 5))
        let existing = app.buttons["기존 인물"]
        XCTAssertTrue(waitUntil(timeout: 10) { existing.exists && existing.isEnabled })
        capture("face-sheet")
        existing.tap()
        let jimin = app.buttons["지민"]
        XCTAssertTrue(jimin.appears(within: 5))
        jimin.tap()
        let save = app.buttons["사진 1장에 지민 이름 붙이기"]
        XCTAssertTrue(save.appears(within: 5))
        // 얼굴 하나라 고르는 격자가 없다.
        XCTAssertFalse(app.buttons["얼굴 1"].exists)
        capture("face-confirm")
        save.tap()

        let named = app.buttons["지민 얼굴"]
        XCTAssertTrue(named.appears(within: 5), "named")
        capture("info-named")
        XCTAssertTrue(app.descendants(matching: .any)["지민 · 얼굴에 이름을 붙였어요"].firstMatch.appears(within: 5), "notice")
        XCTAssertFalse(unnamed.exists)
        XCTAssertTrue(app.buttons["되돌리기"].firstMatch.exists, "undo")

        named.tap()
        let notThem = app.buttons["이 사람이 아니에요"]
        XCTAssertTrue(notThem.appears(within: 5), "menu")
        XCTAssertTrue(app.buttons["지민 사진 보기"].exists)
        capture("named-menu")
        notThem.tap()
        XCTAssertTrue(unnamed.appears(within: 5), "unnamed again")
        XCTAssertTrue(app.descendants(matching: .any)["지민 · 사진 1장에서 뗐어요"].firstMatch.appears(within: 5), "unname notice")
        capture("unnamed-again")
    }
}
