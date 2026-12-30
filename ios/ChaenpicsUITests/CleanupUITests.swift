import XCTest

/// 정리 탭의 큰 사진 그리드. 고른 것과 지워지는 것이 같은지는 단위 테스트(`CleanupSelectionTests`)가 보고,
/// 여기서는 화면에서만 깨지는 것(네모를 눌러 고르기, 막대, 기다리지 않고 칸이 빠지기, 되돌리기)을 본다.
final class CleanupUITests: AppUITestCase {
    private var summary: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS '장 선택 · '")).firstMatch
    }

    /// 칸 오른쪽 위의 네모를 누른다. 칸 가운데는 사진을 크게 여는 자리다.
    private func check(_ cell: XCUIElement) {
        cell.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0)).withOffset(CGVector(dx: -18, dy: 18)).tap()
    }

    private func confirmTrash() {
        let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '사진 ' AND label ENDSWITH '장 삭제'")).firstMatch
        XCTAssertTrue(confirm.appears(within: 5))
        confirm.tap()
    }

    private func undo() {
        open("되돌리기")
        let undoAll = app.buttons.matching(NSPredicate(format: "label ENDSWITH '모두 되돌리기'")).firstMatch
        XCTAssertTrue(undoAll.appears(within: 5))
        undoAll.tap()
    }

    /// 여러 장을 골라 한 번에 휴지통으로 보내면 칸이 바로 빠지고, 되돌리기 한 번에 모두 돌아와야 한다
    func testSelectManyTrashAtOnceAndUndo() {
        app.launch()
        open("정리")
        openCleanupKind("흐린 사진, 흔들림·초점 나감 4장, 11.7MB")
        assertText("흐린 사진 · 4장")
        XCTAssertTrue(waitUntil(timeout: 5) { self.photoButtons.count == 4 })
        capture("cleanup-grid")

        let first = photoButtons.element(boundBy: 0)
        check(first)
        XCTAssertTrue(waitUntil(timeout: 3) { first.isSelected })
        XCTAssertTrue(summary.label.hasPrefix("1장 선택"), summary.label)
        // 고르는 동안 탭 막대를 숨기고 고른 것의 막대를 둔다.
        XCTAssertFalse(app.buttons["폴더"].exists)

        open("모두 고르기")
        XCTAssertTrue(waitUntil(timeout: 3) { self.photoButtons.allElementsBoundByIndex.allSatisfy(\.isSelected) })
        XCTAssertTrue(summary.label.hasPrefix("4장 선택"), summary.label)
        capture("cleanup-selected")

        open("고른 사진 삭제")
        confirmTrash()
        // 저장을 기다리지 않고 칸이 바로 빠지고, 비어 버린 분류는 카드가 빠져 남은 첫 분류로 옮겨 간다.
        XCTAssertTrue(waitUntil(timeout: 3) { !self.app.buttons["흐린 사진, 흔들림·초점 나감 4장, 11.7MB"].exists })
        assertText("큰 동영상 · 1개")
        XCTAssertTrue(app.buttons["폴더"].appears(within: 5))

        undo()
        XCTAssertTrue(waitUntil(timeout: 5) { self.photoButtons.count == 4 })
        assertText("흐린 사진 · 4장")
        XCTAssertFalse(photoButtons.allElementsBoundByIndex.contains(where: \.isSelected))
    }

    /// 서버가 늦어도 지운 칸은 바로 빠지고 위의 용량도 그만큼 줄어야 한다
    func testTrashShrinksTotalWhileSending() {
        app.launchEnvironment["MOCK_DELAY"] = "2"
        app.launch()
        open("정리")
        // 작은 분류는 1.4GB에서 반올림돼 글자가 같다. 1.2GB짜리 동영상을 지운다.
        openCleanupKind("큰 동영상, 1분 넘는 영상 1개, 1.2GB")
        XCTAssertTrue(waitUntil(timeout: 10) { self.photoButtons.count == 1 })
        let total = app.staticTexts.matching(NSPredicate(format: "label MATCHES '^[0-9.,]+(KB|MB|GB)$'")).firstMatch
        let before = total.label
        capture("cleanup-sending-before")

        open("모두 고르기")
        open("고른 사진 삭제")
        confirmTrash()
        XCTAssertTrue(waitUntil(timeout: 2) { !self.app.buttons["큰 동영상, 1분 넘는 영상 1개, 1.2GB"].exists })
        XCTAssertNotEqual(total.label, before, "보내는 동안 용량이 그대로다")
        capture("cleanup-sending-after")
    }

    /// 비슷한 사진 묶음은 남길 사진을 빼고 고르고, 남길 사진까지 고르면 묶음이 통째로 지워진다고 알려야 한다
    func testSimilarGroupKeepsKeptPhoto() {
        app.launch()
        open("정리")
        openCleanupKind("비슷한 사진, 30분 안에 찍음 1묶음, 12.6MB")
        XCTAssertTrue(waitUntil(timeout: 5) { self.photoButtons.count == 5 })
        let kept = app.buttons.matching(NSPredicate(format: "label CONTAINS ', 남길 사진,'")).firstMatch
        XCTAssertTrue(kept.exists)
        capture("cleanup-similar")

        open("이 묶음에서 남길 사진 빼고 4장 고르기")
        // 화면 아래의 칸은 그리지 않아 장 수는 막대로 보고, 보이는 칸은 남길 사진만 빼고 골랐는지 본다.
        XCTAssertTrue(waitUntil(timeout: 3) { self.summary.exists && self.summary.label.hasPrefix("4장 선택") }, summary.label)
        let shown = photoButtons.allElementsBoundByIndex.filter(\.isHittable)
        XCTAssertEqual(shown.map(\.isSelected), shown.map { !$0.label.contains(", 남길 사진,") })
        XCTAssertFalse(kept.isSelected)
        capture("cleanup-similar-selected")

        // 남길 사진까지 고르면 삭제 버튼의 확인 창이 묶음에 남는 사진이 없다고 말한다.
        check(kept)
        XCTAssertTrue(waitUntil(timeout: 3) { kept.isSelected })
        XCTAssertTrue(summary.label.hasPrefix("5장 선택"), summary.label)
        open("고른 사진 삭제")
        let whole = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '이 묶음에는 남는 사진이 없어요'")).firstMatch
        XCTAssertTrue(whole.appears(within: 5))
        capture("cleanup-similar-whole-group")
        tapOutsideDialog()
        XCTAssertTrue(whole.disappears(within: 5))

        check(kept)
        XCTAssertTrue(waitUntil(timeout: 3) { !kept.isSelected })
        open("고른 사진 삭제")
        let partial = app.staticTexts.matching(NSPredicate(format: "label == '사진 4장을 휴지통으로 보내요. 30일 동안 되돌릴 수 있어요.'")).firstMatch
        XCTAssertTrue(partial.appears(within: 5))
        confirmTrash()
        // 남길 사진만 남은 묶음은 더 정리할 것이 없어 목록에서 빠진다.
        XCTAssertTrue(waitUntil(timeout: 3) { !self.app.buttons["비슷한 사진, 30분 안에 찍음 1묶음, 12.6MB"].exists })
        assertText("큰 동영상 · 1개")

        undo()
        XCTAssertTrue(waitUntil(timeout: 5) { self.photoButtons.count == 5 })
        XCTAssertTrue(kept.exists)
    }

    /// 사본 묶음 읽기만 실패하면(500) 다른 분류는 그대로 보이고, 사본 분류 없이 알림을 띄워야 한다.
    func testCopyGroupsFailureKeepsOtherKinds() {
        app.launchEnvironment["MOCK_COPY_GROUPS_FAIL"] = "1"
        app.launch()
        open("정리")
        assertText("정리하면 아낄 수 있는 용량이에요")
        assertText("똑같아 보이는 사진을 불러오지 못했어요")
        // 카드의 이름은 "분류, 설명, 용량"이다. 알림의 글과 겹치지 않게 쉼표까지 본다.
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '똑같아 보이는 사진,'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["다시 시도"].exists)
        capture("copy-failed")
    }

    /// 똑같아 보이는 사진은 지울 사진을 미리 고르지 않고, 크게 넘겨 견준 뒤 고른 칸만 지우며, 묶음 전체를 고르면 알려야 한다.
    /// 서버가 주소를 모르면 분류가 없어야 한다(전 화면). 고른 것과 지울 대상의 계산은 단위 테스트(`CopyCleanupModelTests`)가 본다.
    func testCopyGroupsCompareTrashAndDismiss() {
        app.launchEnvironment["MOCK_NO_COPY_GROUPS"] = "1"
        app.launch()
        open("정리")
        assertText("정리하면 아낄 수 있는 용량이에요")
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '똑같아 보이는 사진'")).firstMatch
        XCTAssertFalse(card.exists)
        capture("copy-before")
        app.terminate()

        app.launchEnvironment["MOCK_NO_COPY_GROUPS"] = nil
        app.launch()
        open("정리")
        XCTAssertTrue(card.appears(within: 5))
        // 세 번째 카드라 반쯤 보인다. 보이는 왼쪽을 누르면 화면이 고른 카드를 가운데로 가져온다.
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        assertText("똑같아 보이는 사진 · 2묶음")
        // 모두 고르면 남길 한 장까지 골라져서 두지 않는다.
        XCTAssertFalse(app.buttons["모두 고르기"].exists)
        assertText("3장 · 일부는 다를 수 있음")
        XCTAssertTrue(waitUntil(timeout: 5) { self.photoButtons.count >= 3 })
        XCTAssertFalse(photoButtons.allElementsBoundByIndex.contains(where: \.isSelected))
        capture("copy-after")
        app.swipeUp()
        capture("copy-after-scrolled")
        app.swipeDown()

        // 크게 열면 그 묶음 안에서만 넘겨 본다.
        photoButtons.element(boundBy: 0).tap()
        page("3장 중 1번째").swipeLeft()
        page("3장 중 2번째")
        capture("copy-compare")
        back(to: "정리")
        assertText("똑같아 보이는 사진 · 2묶음")

        let cells = (0..<3).map { photoButtons.element(boundBy: $0) }
        check(cells[0])
        check(cells[1])
        check(cells[2])
        XCTAssertTrue(waitUntil(timeout: 3) { cells.allSatisfy(\.isSelected) })
        open("고른 사진 삭제")
        let whole = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '이 묶음에는 남는 사진이 없어요'")).firstMatch
        XCTAssertTrue(whole.appears(within: 5))
        capture("copy-whole-group")
        tapOutsideDialog()
        XCTAssertTrue(whole.disappears(within: 5))

        check(cells[2])
        XCTAssertTrue(waitUntil(timeout: 3) { !cells[2].isSelected })
        open("고른 사진 삭제")
        confirmTrash()
        // 한 장만 남은 묶음은 견줄 것이 없어 바로 빠진다.
        assertText("똑같아 보이는 사진 · 1묶음")
        capture("copy-trashed")
        undo()
        assertText("똑같아 보이는 사진 · 2묶음")

        check(photoButtons.element(boundBy: 0))
        open("고른 것 다시 추천 안 함")
        assertText("똑같아 보이는 사진 · 1묶음")
        open("되돌리기")
        assertText("똑같아 보이는 사진 · 2묶음")
    }
}
