import XCTest

@MainActor
final class TabBarUITests: XCTestCase {
    /// 탭을 눌렀을 때, 누른 탭만 선택되고 그 탭의 화면이 보여야 하며 터치 영역은 44pt 이상이어야 한다
    func testTappingTabShowsItsScreen() {
        let app = XCUIApplication()
        app.launch()
        let labels = ["폴더", "정리", "인물"]

        // 처음 선택된 폴더도 다른 탭에서 돌아오며 눌러 본다.
        for label in ["정리", "인물", "폴더"] {
            let tab = app.buttons[label]
            XCTAssertTrue(tab.waitForExistence(timeout: 5))
            tab.tap()

            XCTAssertTrue(app.staticTexts[label].waitForExistence(timeout: 5))
            XCTAssertEqual(labels.filter { app.buttons[$0].isSelected }, [label])
            XCTAssertGreaterThanOrEqual(tab.frame.height, 44)
            XCTAssertGreaterThanOrEqual(tab.frame.width, 44)
            print("TAB \(label) frame=\(tab.frame)")

            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = label
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
    }
}
