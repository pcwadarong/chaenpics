import UIKit
import XCTest

/// 여행 폴더에 블로그 글을 붙이고 빼는 길. 메뉴, 시트, 제목 아래 줄, 여행 목록의 표시가 이어지는지는 화면에서만 보인다.
final class TripBlogUITests: AppUITestCase {
    func testLinkFromMoreMenuThenUnlinkFromTripList() {
        app.launch()
        open("여행, 폴더 3 · 27장")
        open("2026.10 제주, 10.01–10.04, 27장")

        // 시험 기기의 클립보드는 앱과 같이 쓴다. 웹 주소가 있으면 iOS의 붙여넣기 버튼이 뜨고, 누르면 칸에 들어가야 한다.
        UIPasteboard.general.string = "https://example.com/jeju"
        open("더 보기")
        open("블로그 글 연결")
        let field = app.textFields["글 주소"]
        XCTAssertTrue(field.appears(within: 5))
        let paste = app.buttons["붙여넣기"]
        XCTAssertTrue(paste.appears(within: 5))
        capture("after-blog-sheet-paste")
        paste.tap()
        XCTAssertEqual(field.value as? String, "https://example.com/jeju")
        capture("after-blog-sheet")
        app.buttons["연결"].tap()
        XCTAssertTrue(field.disappears(within: 5))

        XCTAssertTrue(app.buttons["블로그 글 열기"].appears(within: 5))
        XCTAssertEqual(app.buttons["블로그 글 열기"].value as? String, "example.com")
        XCTAssertTrue(app.staticTexts["블로그 글을 연결했어요"].appears(within: 5))
        capture("after-trip-folder")

        back(to: "여행")
        let linked = app.buttons["2026.10 제주, 10.01–10.04, 27장, 블로그 글 있음"]
        XCTAssertTrue(linked.appears(within: 5))
        capture("after-trip-list")

        linked.press(forDuration: 1)
        XCTAssertTrue(app.buttons["블로그 글 바꾸기"].appears(within: 5))
        capture("after-trip-menu")
        app.buttons["블로그 글 빼기"].tap()
        XCTAssertTrue(app.buttons["2026.10 제주, 10.01–10.04, 27장"].appears(within: 5))
    }
}
