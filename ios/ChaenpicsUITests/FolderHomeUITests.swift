import XCTest

@MainActor
final class FolderHomeUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// 앱을 열었을 때, 목데이터의 숫자와 폴더가 보이고 누르는 요소는 44pt 이상이어야 한다
    func testHomeShowsLibrarySummary() {
        app.launch()

        XCTAssertTrue(app.staticTexts["폴더 7 · 사진 60장 · 1.6GB"].waitForExistence(timeout: 5))
        capture("home")

        let labels = [
            "검색", "가져오기", "받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요",
            "날짜별, 연·월·주·달력", "메모, 3장", "즐겨찾기, 7장", "폴더 정렬", "새 폴더",
            "여행, 폴더 3 · 27장", "간직, 6장", "블로그 대기, 9장", "아카이브, 8장",
        ]
        for label in labels {
            let button = app.buttons[label]
            XCTAssertTrue(button.exists, label)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, label)
            XCTAssertGreaterThanOrEqual(button.frame.width, 44, label)
        }
    }

    /// 메모와 즐겨찾기를 눌렀을 때, 모아 본 사진이 보이고 쓸어 넘겨 홈으로 돌아올 수 있어야 한다
    func testCollectionsOpenAndSwipeBack() {
        app.launch()

        app.buttons["메모, 3장"].tap()
        XCTAssertTrue(app.staticTexts["3장"].waitForExistence(timeout: 5))
        capture("memos")
        app.buttons["폴더로 돌아가기"].tap()

        XCTAssertTrue(app.buttons["즐겨찾기, 7장"].waitForExistence(timeout: 5))
        app.buttons["즐겨찾기, 7장"].tap()
        XCTAssertTrue(app.images["필름 사진, 2026.10.02 · 애월, 즐겨찾기"].firstMatch.waitForExistence(timeout: 5))
        // XCUITest는 VoiceOver에서 숨긴 이미지도 세므로 라벨이 있는 것만 본다.
        let photos = app.images.matching(NSPredicate(format: "label != ''")).allElementsBoundByIndex
        XCTAssertEqual(photos.count, 7)
        // 사진이 칸 밖으로 넘치면 VoiceOver 영역이 옆 칸과 겹친다.
        let frames = photos.map(\.frame)
        for (index, frame) in frames.enumerated() {
            XCTAssertFalse(frames[(index + 1)...].contains { $0.intersects(frame) })
        }
        capture("favorites")
        swipeFromLeftEdge()
        XCTAssertTrue(app.buttons["새 폴더"].waitForExistence(timeout: 5))

        // 홈에서 한 번 더 쓸어도 화면이 멈추지 않아야 한다.
        swipeFromLeftEdge()
        app.buttons["메모, 3장"].tap()
        XCTAssertTrue(app.buttons["폴더로 돌아가기"].waitForExistence(timeout: 5))
    }

    /// 새 폴더를 만들었을 때, 빈 폴더와 이름이 긴 폴더가 목록에 바로 보여야 한다
    func testCreatedFolderAppears() {
        app.launch()
        app.buttons["새 폴더"].tap()
        XCTAssertTrue(app.textFields["새 폴더 이름"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["만들기"].isEnabled)
        capture("new-folder-sheet")
        app.textFields["새 폴더 이름"].typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        capture("new-folder-sheet-no-keyboard")
        app.buttons["닫기"].tap()

        createFolder("빈 폴더")
        XCTAssertTrue(app.staticTexts["폴더 8 · 사진 60장 · 1.6GB"].exists)
        // 최근에 만든 폴더가 맨 앞이다.
        XCTAssertLessThan(app.buttons["빈 폴더, 0장"].frame.minY, app.buttons["간직, 6장"].frame.minY)
        let longName = "블로그에 쓰고 나서 지울 사진을 잠깐 모아 두는 아주 긴 이름의 폴더"
        createFolder(longName)
        scrollTo(app.buttons["\(longName), 0장"])
        capture("long-name")

        app.buttons["새 폴더"].tap()
        app.textFields["새 폴더 이름"].typeText("빈 폴더 ")
        app.buttons["만들기"].tap()
        XCTAssertTrue(app.staticTexts["이미 있는 폴더예요"].waitForExistence(timeout: 5))
        capture("duplicate-name")
    }

    /// 폴더가 많을 때, 마지막 폴더까지 내려가 볼 수 있어야 한다
    func testManyFoldersScroll() {
        app.launch()
        for number in 1...16 {
            createFolder("폴더 \(number)")
        }
        capture("many-folders-top")
        XCTAssertLessThan(app.buttons["폴더 16, 0장"].frame.minY, app.buttons["폴더 14, 0장"].frame.minY)
        chooseSort("이름순")
        XCTAssertLessThan(app.buttons["간직, 6장"].frame.minY, app.buttons["폴더 1, 0장"].frame.minY)
        capture("sort-by-name")
        scrollTo(app.buttons["폴더 16, 0장"])
        capture("many-folders-bottom")
    }

    /// 저장하는 동안에는 시트를 닫을 수 없고, 저장이 끝나면 닫혀야 한다
    func testSheetStaysOpenWhileSaving() {
        // 느린 기기에서도 끌어 내리기를 확인하기 전에 저장이 끝나지 않을 만큼 길게 둔다.
        app.launchEnvironment = ["MOCK_DELAY": "10"]
        app.launch()
        let nameField = app.textFields["새 폴더 이름"]
        XCTAssertTrue(app.buttons["새 폴더"].waitForExistence(timeout: 25))
        app.buttons["새 폴더"].tap()
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.typeText("느린 폴더")
        app.buttons["만들기"].tap()
        XCTAssertFalse(app.buttons["닫기"].isEnabled)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.12))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.95)))
        XCTAssertTrue(nameField.exists)
        capture("new-folder-saving")

        XCTAssertTrue(nameField.waitForNonExistence(timeout: 25))
        XCTAssertTrue(app.buttons["느린 폴더, 0장"].waitForExistence(timeout: 5))
    }

    /// 읽지 못했을 때, 다시 시도를 누르면 진행 중임을 보이고 목록이 나와야 한다
    func testRetryRecovers() {
        app.launchEnvironment = ["MOCK_DELAY": "3", "MOCK_FAILED_READS": "1"]
        app.launch()
        XCTAssertTrue(app.buttons["다시 시도"].waitForExistence(timeout: 10))
        capture("load-failed")
        app.buttons["다시 시도"].tap()
        XCTAssertTrue(app.buttons["불러오는 중"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["불러오는 중"].isEnabled)
        capture("load-retrying")
        XCTAssertTrue(app.buttons["새 폴더"].waitForExistence(timeout: 10))
    }

    /// 글자 크기를 가장 크게 했을 때도, 만들기까지 할 수 있어야 한다
    func testLargestTextSize() {
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.buttons["검색"].waitForExistence(timeout: 5))
        capture("largest-text-1")
        scrollTo(app.buttons["새 폴더"])
        capture("largest-text-2")
        app.buttons["새 폴더"].tap()
        XCTAssertTrue(app.textFields["새 폴더 이름"].waitForExistence(timeout: 5))
        app.textFields["새 폴더 이름"].typeText("큰 글자")
        capture("largest-text-sheet")
        app.buttons["만들기"].tap()
        XCTAssertTrue(app.textFields["새 폴더 이름"].waitForNonExistence(timeout: 5))
        scrollTo(app.buttons["큰 글자, 0장"])
        capture("largest-text-3")
    }

    private func swipeFromLeftEdge() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
    }

    private func createFolder(_ name: String) {
        let button = app.buttons["새 폴더"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        let field = app.textFields["새 폴더 이름"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText(name)
        app.buttons["만들기"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    }

    private func chooseSort(_ label: String) {
        app.buttons["폴더 정렬"].tap()
        app.buttons[label].tap()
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
