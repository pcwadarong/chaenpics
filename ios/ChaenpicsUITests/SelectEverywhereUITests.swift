import XCTest

/// 즐겨찾기와 다른 탭에서 연 연결 보기에서 손가락으로 고르는지. 무엇이 고른 것에서 빠지는지는 단위 테스트(`SelectEverywhereTests`)가 본다.
final class SelectEverywhereUITests: AppUITestCase {
    private var selectedCount: Int? {
        let summary = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '장 선택'")).firstMatch
        guard summary.exists else { return nil }
        return Int(summary.label.prefix { $0.isNumber })
    }

    /// 첫 칸을 꾹 누른 채 옆으로 두 칸 끈다.
    private func pressAndDragAcrossFirstRow() {
        let cells = photoButtons.allElementsBoundByIndex.filter(\.isHittable).prefix(3)
        XCTAssertEqual(cells.count, 3)
        let start = CGPoint(x: cells[0].frame.midX, y: cells[0].frame.midY)
        let end = CGPoint(x: cells[2].frame.midX, y: cells[2].frame.midY)
        let path: [(point: CGPoint, time: Double)] = [(start, 0), (start, 0.8)]
            + (1...8).map { step in
                let t = Double(step) / 8
                return (CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t), 0.8 + 0.4 * t)
            }
        XCTAssertTrue(TouchSynthesis.perform([.init(moves: path, liftAt: 1.3)]), "터치를 보내지 못했다")
    }

    /// 두 손가락을 벌려 한 줄의 칸 수를 줄인다. 칸이 커졌는지 돌려준다.
    private func spreadGrid() -> Bool {
        let cell = photoButtons.firstMatch
        let before = cell.frame.width
        let (x, y) = (app.frame.midX, app.frame.midY)
        XCTAssertTrue(TouchSynthesis.perform([
            .init(moves: [(CGPoint(x: x - 30, y: y - 30), 0), (CGPoint(x: x - 130, y: y - 130), 0.5)], liftAt: 0.6),
            .init(moves: [(CGPoint(x: x + 30, y: y + 30), 0), (CGPoint(x: x + 130, y: y + 130), 0.5)], liftAt: 0.6),
        ]), "터치를 보내지 못했다")
        return waitUntil(timeout: 3) { photoButtons.firstMatch.frame.width > before + 10 }
    }

    /// 꾹 눌러 끌어 고르고, 한 장의 즐겨찾기를 끈 뒤 탭 아래 알림으로 되돌린다.
    func testFavoritesPressDragPinchAndUndo() {
        app.launch()
        open("즐겨찾기, 7장")
        XCTAssertTrue(photoButtons.firstMatch.appears(within: 5))
        capture("favorites")

        pressAndDragAcrossFirstRow()
        XCTAssertTrue(waitUntil(timeout: 5) { selectedCount == 3 }, "꾹 눌러 끈 세 칸이 골라지지 않았다: \(String(describing: selectedCount))")
        capture("favorites-selecting")
        app.buttons["선택 취소"].tap()
        XCTAssertTrue(waitUntil(timeout: 3) { selectedCount == nil })

        app.buttons["선택"].tap()
        photoButtons.firstMatch.tap()
        XCTAssertTrue(waitUntil(timeout: 3) { selectedCount == 1 })
        app.buttons["고른 사진 즐겨찾기"].tap()
        XCTAssertTrue(app.staticTexts["6장"].appears(within: 5), "즐겨찾기를 끈 사진이 빠지지 않았다")
        XCTAssertTrue(app.buttons["되돌리기"].appears(within: 5))
        capture("favorites-undo-notice")
        app.buttons["되돌리기"].tap()
        open("즐겨찾기 되돌리기")
        XCTAssertTrue(app.staticTexts["7장"].appears(within: 5), "되돌렸는데 돌아오지 않았다")

        // 모두 골라 즐겨찾기에서 빼면 빈 선택 막대 없이 고르기가 끝난다. 이 끝은 단위 테스트 틀에서 접근성 정보가 늦게 바뀌어 여기서 본다.
        app.buttons["선택"].tap()
        for cell in photoButtons.allElementsBoundByIndex where cell.isHittable { cell.tap() }
        XCTAssertTrue(waitUntil(timeout: 3) { selectedCount == 7 }, "일곱 장이 골라지지 않았다: \(String(describing: selectedCount))")
        app.buttons["고른 사진 즐겨찾기"].tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label CONTAINS '즐겨찾기에서 빼기'")).firstMatch
        XCTAssertTrue(confirm.appears(within: 5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["즐겨찾기한 사진이 없어요"].appears(within: 5))
        XCTAssertTrue(waitUntil(timeout: 3) { selectedCount == nil && !app.buttons["선택 취소"].exists })
        XCTAssertFalse(app.buttons["선택"].isEnabled)
        capture("favorites-emptied")
        XCTAssertTrue(app.buttons["되돌리기"].appears(within: 5))
        app.buttons["되돌리기"].tap()
        open("7장 모두 되돌리기")
        XCTAssertTrue(app.staticTexts["7장"].appears(within: 5), "모두 되돌렸는데 돌아오지 않았다")

        XCTAssertTrue(spreadGrid(), "벌려도 칸이 커지지 않았다")
        capture("favorites-spread")
    }

    /// 사진 정보의 태그를 열어 고르고, 그 탭 아래 알림으로 되돌린다. 칸은 꾹 눌러 끌어서도 고른다.
    private func selectAndUndoInTag(_ prefix: String) {
        XCTAssertTrue(app.staticTexts["가운데 콩이, 14장"].appears(within: 5) || app.otherElements["가운데 콩이, 14장"].exists)
        XCTAssertTrue(photoButtons.firstMatch.appears(within: 5))
        capture("\(prefix)-tag")
        pressAndDragAcrossFirstRow()
        XCTAssertTrue(waitUntil(timeout: 5) { (selectedCount ?? 0) >= 2 }, "꾹 눌러 끌었는데 고르지 않았다")
        capture("\(prefix)-tag-selecting")
        app.buttons["선택 취소"].tap()
        XCTAssertTrue(waitUntil(timeout: 3) { selectedCount == nil })
        app.buttons["선택"].tap()
        photoButtons.firstMatch.tap()
        XCTAssertTrue(waitUntil(timeout: 3) { selectedCount == 1 }, "누른 칸이 골라지지 않았다")
        app.buttons["고른 사진 즐겨찾기"].tap()
        XCTAssertTrue(app.buttons["되돌리기"].appears(within: 5), "\(prefix) 탭에 되돌리기 알림이 없다")
        capture("\(prefix)-tag-undo-notice")
        app.buttons["되돌리기"].tap()
        open("즐겨찾기 되돌리기")
        XCTAssertTrue(app.buttons["되돌리기"].disappears(within: 5))
    }

    /// 콩이가 붙은 라이브 포토(2026.12.17)의 정보에서 콩이를 연다.
    private func openKongi() {
        open("라이브 포토, 2026.12.17 · 여의도")
        open("정보 보기")
        open("콩이")
    }

    func testTagFromFolderTab() {
        app.launch()
        openInbox()
        openKongi()
        selectAndUndoInTag("folders")
    }

    func testTagFromDaysTab() {
        app.launch()
        open("날짜별")
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "연")).firstMatch.tap()
        openKongi()
        selectAndUndoInTag("days")
    }
}
