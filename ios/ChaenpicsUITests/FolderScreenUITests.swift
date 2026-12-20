import XCTest

@MainActor
final class FolderScreenUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// 여행 / 2026.10 제주 / 1일차까지 들어갔을 때, 경로로 바로 위와 맨 위 폴더까지 돌아올 수 있어야 한다
    func testBreadcrumbs() {
        app.launch()
        open("여행, 폴더 3 · 27장")
        XCTAssertTrue(app.staticTexts["사진 27장은 모두 하위 폴더에 있어요"].waitForExistence(timeout: 5))
        capture("travel")
        open("2026.10 제주, 27장")
        XCTAssertTrue(app.staticTexts["이 폴더에 바로 든 사진 · 4장"].waitForExistence(timeout: 5))
        capture("jeju")
        open("1일차, 12장")
        XCTAssertTrue(app.staticTexts["2026.10.02 금, 애월 · 협재"].waitForExistence(timeout: 5))
        capture("day1")

        app.buttons["2026.10 제주 폴더로 돌아가기"].tap()
        XCTAssertTrue(app.buttons["2일차, 11장"].waitForExistence(timeout: 5))
        open("2일차, 11장")
        XCTAssertTrue(app.buttons["2026.10 제주 폴더로 돌아가기"].waitForExistence(timeout: 5))
        app.buttons["여행 폴더로 돌아가기"].tap()
        XCTAssertTrue(app.staticTexts["사진 27장은 모두 하위 폴더에 있어요"].waitForExistence(timeout: 5))
        open("2026.10 제주, 27장")
        open("1일차, 12장")
        XCTAssertTrue(app.buttons["2026.10 제주 폴더로 돌아가기"].waitForExistence(timeout: 5))
        app.buttons["폴더로 돌아가기"].tap()
        XCTAssertTrue(app.buttons["새 폴더"].waitForExistence(timeout: 5))
    }

    /// 칩을 골랐을 때, 하위 폴더까지 모두 맞는 사진만 남고 다 풀면 바로 든 사진으로 돌아와야 한다
    func testFilterChips() {
        app.launch()
        open("여행, 폴더 3 · 27장")
        open("2026.10 제주, 27장")
        XCTAssertTrue(app.buttons["전체"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["전체"].isSelected)
        for label in ["선택", "전체", "즐겨찾기", "콩이", "하위 폴더 만들기", "1일차, 12장", "여행 폴더로 돌아가기"] {
            let frame = app.buttons[label].frame
            XCTAssertGreaterThanOrEqual(frame.height.rounded(), 44, label)
            XCTAssertGreaterThanOrEqual(frame.width.rounded(), 44, label)
        }

        app.buttons["콩이"].tap()
        app.buttons["엄마"].tap()
        XCTAssertTrue(app.staticTexts["콩이 + 엄마가 함께 나온 사진 · 3장 · 하위 폴더 포함"].waitForExistence(timeout: 5))
        XCTAssertEqual(photoButtons.count, 3)
        XCTAssertTrue(app.buttons["콩이"].isSelected)
        XCTAssertFalse(app.buttons["바다"].isSelected)
        XCTAssertFalse(app.buttons["전체"].isSelected)
        capture("filter-people")
        app.buttons["즐겨찾기"].tap()
        XCTAssertTrue(app.staticTexts["즐겨찾기 + 콩이 + 엄마 사진 · 2장 · 하위 폴더 포함"].waitForExistence(timeout: 5))
        app.buttons["바다"].tap()
        XCTAssertTrue(app.staticTexts["조건에 모두 맞는 사진이 없어요"].waitForExistence(timeout: 5))
        capture("filter-empty")
        app.buttons["전체"].tap()
        XCTAssertTrue(app.staticTexts["이 폴더에 바로 든 사진 · 4장"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["콩이"].isSelected)
        XCTAssertTrue(app.buttons["전체"].isSelected)
    }

    /// 묶음을 눌렀을 때 펼쳐지고 다시 접히며, 사진을 누르면 사진 정보로 가고 돌아와도 펼친 채여야 한다
    func testStackAndPhoto() {
        app.launch()
        open("여행, 폴더 3 · 27장")
        open("2026.10 제주, 27장")
        open("2일차, 11장")
        let stack = app.buttons["묶음 5장, 사진, 2026.10.03 · 서귀포, 즐겨찾기"]
        XCTAssertTrue(stack.waitForExistence(timeout: 5))
        XCTAssertEqual(photoButtons.count, 7)
        capture("stack-collapsed")
        stack.tap()
        XCTAssertTrue(app.buttons["묶음 접기"].waitForExistence(timeout: 5))
        XCTAssertEqual(photoButtons.count, 11)
        XCTAssertGreaterThanOrEqual(app.buttons["묶음 접기"].frame.height.rounded(), 44)
        capture("stack-expanded")

        app.buttons["사진, 2026.10.03 · 서귀포, 즐겨찾기"].tap()
        XCTAssertTrue(app.staticTexts["사진 정보"].waitForExistence(timeout: 5))
        capture("photo-info")
        app.buttons["2일차 폴더로 돌아가기"].tap()
        XCTAssertTrue(app.buttons["묶음 접기"].waitForExistence(timeout: 5))
        app.buttons["묶음 접기"].tap()
        XCTAssertTrue(stack.waitForExistence(timeout: 5))
    }

    /// 받은 편지함에서는 하위 폴더를 만들 수 없고, 동영상 길이가 보여야 한다
    func testInbox() {
        app.launch()
        open("받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요")
        XCTAssertTrue(app.buttons["동영상, 2026.12.16 · 여의도, 12분 34초"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["하위 폴더 만들기"].exists)
        capture("inbox")
    }

    /// 하위 폴더를 만들었을 때, 바로 보이고 들어갈 수 있으며 같은 이름은 막아야 한다
    func testCreateSubfolder() {
        app.launch()
        open("간직, 6장")
        createSubfolder("인물")
        open("인물, 0장")
        XCTAssertTrue(app.staticTexts["아직 사진이 없어요"].waitForExistence(timeout: 5))
        capture("empty-folder")

        // 깊이 들어가도 가까운 폴더로 돌아갈 수 있어야 한다.
        let names = ["이름이 조금 긴 하위 폴더", "그 안의 하위 폴더", "더 안쪽 폴더"]
        for name in names {
            createSubfolder(name)
            open("\(name), 0장")
            XCTAssertTrue(app.staticTexts["아직 사진이 없어요"].waitForExistence(timeout: 5))
        }
        capture("deep-path")
        XCTAssertTrue(app.buttons["그 안의 하위 폴더 폴더로 돌아가기"].isHittable)
        app.buttons["그 안의 하위 폴더 폴더로 돌아가기"].tap()

        XCTAssertTrue(app.buttons["더 안쪽 폴더, 0장"].waitForExistence(timeout: 5))
        app.buttons["하위 폴더 만들기"].tap()
        XCTAssertTrue(app.textFields["새 폴더 이름"].waitForExistence(timeout: 5))
        app.textFields["새 폴더 이름"].typeText("더 안쪽 폴더")
        app.buttons["만들기"].tap()
        XCTAssertTrue(app.staticTexts["이미 있는 폴더예요"].waitForExistence(timeout: 5))
    }

    /// 글자 크기를 가장 크게 했을 때도, 거르고 사진을 볼 수 있어야 한다
    func testLargestTextSize() {
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.buttons["검색"].waitForExistence(timeout: 5))
        scrollTo(app.buttons["여행, 폴더 3 · 27장"])
        open("여행, 폴더 3 · 27장")
        open("2026.10 제주, 27장")
        XCTAssertTrue(app.buttons["1일차, 12장"].waitForExistence(timeout: 5))
        capture("largest-folder-1")
        scrollTo(app.buttons["콩이"])
        app.buttons["콩이"].tap()
        app.swipeUp()
        capture("largest-folder-2")

        scrollTo(app.buttons["묶음 5장, 사진, 2026.10.03 · 서귀포, 즐겨찾기"])
        open("묶음 5장, 사진, 2026.10.03 · 서귀포, 즐겨찾기")
        XCTAssertTrue(app.buttons["묶음 접기"].waitForExistence(timeout: 5))
        capture("largest-folder-stack")
        // 글자가 커져도 접는 버튼이 칸을 벗어나지 않아야 한다.
        let cell = app.buttons["사진, 2026.10.03 · 서귀포"].firstMatch.frame
        XCTAssertTrue(cell.insetBy(dx: -0.5, dy: -0.5).contains(app.buttons["묶음 접기"].frame))
    }

    /// 칩을 고르고 풀거나 묶음을 펼쳤을 때, 스크롤하지 않았으면 화면 위쪽이 제자리에 있어야 한다
    func testContentStaysInPlace() {
        app.launch()
        let back = app.buttons["폴더로 돌아가기"]
        open("메모, 3장")
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        let top = back.frame.minY
        back.tap()
        open("여행, 폴더 3 · 27장")
        open("2026.10 제주, 27장")
        for label in ["콩이", "엄마", "전체", "바다"] {
            open(label)
            XCTAssertEqual(back.frame.minY, top, accuracy: 0.5, label)
        }
        open("묶음 5장, 사진, 2026.10.03 · 서귀포, 즐겨찾기")
        XCTAssertTrue(app.buttons["묶음 접기"].waitForExistence(timeout: 5))
        XCTAssertEqual(back.frame.minY, top, accuracy: 0.5)
    }

    private var photoButtons: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label CONTAINS ', 2026.'"))
    }

    private func open(_ label: String) {
        let button = app.buttons[label]
        XCTAssertTrue(button.waitForExistence(timeout: 5), label)
        button.tap()
    }

    private func createSubfolder(_ name: String) {
        open("하위 폴더 만들기")
        let field = app.textFields["새 폴더 이름"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText(name)
        app.buttons["만들기"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    }

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<12 where !element.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }

    private func capture(_ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
