import XCTest

/// 정리 탭 "날짜 추천". 어떤 사진에 어떤 날이 가는지와 되돌리기는 단위 테스트(`DateSuggestionCleanupTests`)가 보고,
/// 여기서는 화면에서만 깨지는 것(폰이 견준 뒤 카드가 나오기, 네모로 고르기, 막대, 장 수 확인 뒤 줄이 빠지기)을 본다.
/// 목데이터의 필름 스캔(2026.03.18)에 나온 사람이 휴대폰 사진 한 장(2026.11.15)에만 있다.
final class DateCleanupUITests: AppUITestCase {
    func testPickSuggestionAndMatchDate() {
        app.launch()
        open("정리")
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '날짜 추천, 날짜를 짐작한 사진 '")).firstMatch
        // 목록을 읽은 뒤 폰에서 견준 만큼 카드가 나온다.
        XCTAssertTrue(card.appears(within: 10))
        openCleanupKind(card.label)

        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '추천 날짜 2026.11.15'")).firstMatch
        XCTAssertTrue(row.appears(within: 5))
        XCTAssertTrue(row.label.contains("같은 사람"), row.label)
        Thread.sleep(forTimeInterval: 0.5)
        capture("date-cleanup-rows")

        // 왼쪽 사진(짐작한 사진) 오른쪽 위의 네모를 누른다. 사진 가운데는 크게 여는 자리다.
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: -24, dy: 18)).tap()
        XCTAssertTrue(waitUntil(timeout: 3) { row.isSelected })
        XCTAssertFalse(app.buttons["폴더"].exists)
        capture("date-cleanup-picked")

        open("고른 사진 추천한 날로 날짜 맞추기")
        let confirm = app.buttons["사진 1장 날짜 맞추기"]
        XCTAssertTrue(confirm.appears(within: 5))
        capture("date-cleanup-confirm")
        confirm.tap()

        // 저장을 기다리지 않고 줄이 빠지고, 되돌리기 알림이 뜬다.
        XCTAssertTrue(waitUntil(timeout: 5) { !row.exists })
        XCTAssertTrue(app.buttons["되돌리기"].appears(within: 5))
        Thread.sleep(forTimeInterval: 0.5)
        capture("date-cleanup-done")
    }
}
