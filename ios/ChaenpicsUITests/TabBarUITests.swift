import XCTest

/// 탭마다 접근성 요소가 하나인지. 아이콘과 글자가 버튼 안의 요소로 따로 잡히면 탭 이름이 두 번 나오고
/// 아이콘이 이름("gearshape")으로 읽힌다. 앱 창에서만 생겨 단위 테스트의 창으로는 보이지 않는다.
final class TabBarUITests: AppUITestCase {
    func testEachTabIsOneButton() {
        app.launch()
        XCTAssertTrue(app.buttons["폴더"].appears(within: 10))
        for (label, icon) in [("폴더", "folder"), ("날짜별", "calendar"), ("정리", "sparkles.2"), ("인물", "person.2"), ("설정", "gearshape")] {
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", label)).count, 1, label)
            XCTAssertFalse(app.buttons[icon].exists, icon)
            // 다섯 칸이 되어도 누르는 자리가 44pt 아래로 줄지 않아야 한다.
            let frame = app.buttons[label].frame
            XCTAssertGreaterThanOrEqual(frame.width, 44, label)
            XCTAssertGreaterThanOrEqual(frame.height, 44, label)
        }
        XCTAssertTrue(app.buttons["폴더"].isSelected)
        app.buttons["정리"].tap()
        XCTAssertTrue(app.buttons["정리"].isSelected)
        XCTAssertFalse(app.buttons["폴더"].isSelected)
    }
}
