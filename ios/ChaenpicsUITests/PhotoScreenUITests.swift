import XCTest

final class PhotoScreenUITests: AppUITestCase {
    /// 받은 편지함의 사진 순서대로. 보이는 사진과 정보가 같은 사진인지 파일 이름으로 가린다.
    private static let inboxFiles = [
        "IMG_4014.HEIC · 2.8MB", "IMG_4007.HEIC · 2.8MB", "IMG_4021.HEIC · 4.6MB", "IMG_4028.MOV · 1.2GB",
        "IMG_4035.PNG · 1.1MB", "IMG_4042.HEIC · 2.8MB", "IMG_4049.HEIC · 2.8MB", "IMG_4056.HEIC · 2.8MB",
        "IMG_4070.HEIC · 14.2MB", "IMG_4063.HEIC · 2.8MB",
    ]

    /// 들어가면 사진만 보이고, 위로 쓸면 사진이 작아지며 정보가 올라와야 한다. 열린 채 넘기면 그 사진의 정보가 열려 있고,
    /// 아래로 쓸면 닫혀 사진만 남는다. 그 사진에 메모를 쓰다 닫으려 하면 글이 남아 이어서 저장할 수 있고,
    /// 라이브를 끄면 보통 사진이 되며, 태그를 바꾸고 돌아가면 폴더의 칩과 거르기가 바로 맞아야 한다
    func testPhotoInfoSlidesUp() {
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        let whole = page("10장 중 2번째").frame.height
        XCTAssertFalse(app.staticTexts["정보"].exists)
        app.buttons["즐겨찾기"].tap()
        XCTAssertTrue(app.buttons["즐겨찾기 해제"].appears(within: 5))
        capture("photo-only")

        drag(from: 0.75, to: 0.25)
        assertText("정보")
        assertText(Self.inboxFiles[1])
        XCTAssertLessThan(page("10장 중 2번째").frame.height, whole / 2)
        XCTAssertTrue(app.buttons["정보 닫기"].exists)
        capture("info-open")

        page("10장 중 2번째").swipeLeft()
        let next = page("10장 중 3번째")
        assertText(Self.inboxFiles[2])
        // 라이브 포토다. 길게 누르면 영상만 재생하고 정보는 열린 채다.
        XCTAssertTrue(next.label.hasPrefix("라이브 포토"))
        next.press(forDuration: 1)
        XCTAssertTrue(app.staticTexts["정보"].exists)

        // 열렸을 때 사진은 화면 위쪽 4분의 1 안에 있다.
        drag(from: 0.18, to: 0.7)
        XCTAssertTrue(app.staticTexts["정보"].disappears(within: 5))
        XCTAssertGreaterThan(page("10장 중 3번째").frame.height, whole * 0.9)
        XCTAssertTrue(app.buttons["정보 보기"].exists)
        capture("photo-only-again")
        open("정보 보기")
        assertText("정보")

        open("태그 추가")
        let sea = app.buttons["바다"]
        XCTAssertTrue(sea.appears(within: 5))
        XCTAssertFalse(sea.isSelected)
        sea.tap()
        // 시트 뒤의 사진 정보에도 같은 이름의 버튼이 있다.
        app.buttons.matching(NSPredicate(format: "label == '콩이' AND selected == true")).firstMatch.tap()
        capture("tag-sheet")
        app.buttons["닫기"].tap()
        XCTAssertTrue(app.buttons["바다"].appears(within: 5))
        XCTAssertFalse(app.buttons["콩이"].exists)

        open("메모 추가")
        let memo = app.textFields["메모"]
        XCTAssertTrue(memo.appears(within: 5))
        XCTAssertTrue(app.keyboards.firstMatch.appears(within: 5))
        memo.typeText("첫 줄\n둘째 줄")
        capture("memo-sheet")
        XCTAssertTrue(app.buttons["저장"].isHittable, "키보드가 저장 버튼을 가렸다")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.12))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.9)))
        app.buttons["닫기"].tap()
        assertText("저장하지 않은 글이 있어요. 닫으면 사라져요")
        capture("memo-unsaved")
        app.buttons["계속 쓰기"].tap()
        app.buttons["저장"].tap()
        XCTAssertTrue(app.buttons["첫 줄\n둘째 줄"].appears(within: 5))
        capture("memo-saved")

        // 라이브를 끄면 장 수를 확인받은 뒤 보통 사진이 되고, 탭 아래에 되돌리기 알림이 나온다.
        let liveOff = app.buttons["라이브 끄기"]
        scrollTo(liveOff, in: app.scrollViews["사진 화면"])
        capture("live-on")
        liveOff.tap()
        open("1장 라이브 끄기")
        XCTAssertTrue(app.buttons["라이브 다시 켜기"].appears(within: 5))
        assertText("사진 1장의 라이브를 껐어요. 30일 안에 다시 켤 수 있어요")
        XCTAssertFalse(page("10장 중 3번째").label.hasPrefix("라이브 포토"))
        capture("live-off")
        back(to: "받은 편지함")
        open("바다")
        XCTAssertTrue(waitUntil(timeout: 5) { photoButtons.count == 1 })
        XCTAssertFalse(app.buttons["콩이"].exists)
        open("전체")
        XCTAssertTrue(app.buttons["사진, 2026.12.18 · 서울, 즐겨찾기"].appears(within: 5))

        // 위치 없는 사진에는 같은 날 사진의 장소를 제안하고, 시트에서 장 수를 확인받은 뒤에만 넣는다.
        open("사진, 2026.12.14")
        open("정보 보기")
        let borrow = app.buttons["이 장소 쓰기"]
        scrollTo(borrow, in: app.scrollViews["사진 화면"])
        capture("place-suggestion")
        borrow.tap()
        XCTAssertTrue(app.buttons["1장 이 장소 넣기"].appears(within: 5))
        capture("place-borrow")
        app.buttons["1장 이 장소 넣기"].tap()
        assertText("사진 1장에 같은 날 사진의 장소를 넣었어요")
        XCTAssertTrue(app.buttons["이 장소 쓰기"].disappears(within: 5))
        capture("place-borrowed")
    }

    /// 큰 사진이 늦게 읽힐 때 이어서 빠르게 넘겨도, 보이는 사진과 정보가 같고 누른 별은 그 사진에 저장되어야 한다
    func testRapidSwipesKeepPhotoAndInfoTogether() {
        app.launchEnvironment.merge(["MOCK_DELAY": "0.3", "MOCK_LARGE_THUMBNAIL_DELAY": "0.3"]) { _, new in new }
        app.launch()
        openInbox()
        open("사진, 2026.12.18")
        page("10장 중 1번째")
        open("정보 보기")

        // 가끔만 어긋나는 문제라, 고칠 때는 TEST_RUNNER_SWIPE_ROUNDS로 더 많이 되풀이해 본다.
        let rounds = Int(ProcessInfo.processInfo.environment["SWIPE_ROUNDS"] ?? "") ?? 8
        var mismatches: [String] = []
        for round in 0..<rounds {
            let isForward = round.isMultiple(of: 2)
            for _ in 0..<5 {
                app.coordinate(withNormalizedOffset: CGVector(dx: isForward ? 0.9 : 0.2, dy: 0.17)).press(
                    forDuration: 0.01,
                    thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: isForward ? 0.2 : 0.9, dy: 0.17)),
                    withVelocity: 5_000, thenHoldForDuration: 0
                )
            }
            // 어긋나면 다음에 넘길 때까지 그대로라, 맞을 때까지 기다려도 놓치지 않는다.
            let isTogether = waitUntil(timeout: 3) { shownIndex.map { fileText == Self.inboxFiles[$0] } ?? false }
            if !isTogether {
                mismatches.append("\(round)번째: \(shownIndex.map { "\($0 + 1)" } ?? "?")번째 사진에 \(fileText)")
            }
        }
        XCTAssertEqual(mismatches, [])

        // 앞뒤로 같은 수만큼 넘겨 처음 연 사진에 와 있다. 늘 처음 사진에 저장되는 실수도 잡게 옆 사진의 별을 누른다.
        let last = shownIndex ?? 0
        let isAtEnd = last == Self.inboxFiles.count - 1
        let shown = page("10장 중 \(last + 1)번째")
        if isAtEnd { shown.swipeRight() } else { shown.swipeLeft() }
        let label = page("10장 중 \(isAtEnd ? last : last + 2)번째").label
        app.buttons["즐겨찾기"].tap()
        XCTAssertTrue(app.buttons["즐겨찾기 해제"].appears(within: 5))
        back(to: "받은 편지함")
        let saved = app.buttons["\(label), 즐겨찾기"]
        for _ in 0..<4 where !saved.appears(within: 2) { app.swipeUp() }
        XCTAssertTrue(saved.exists, label)
    }

    /// 두 손가락으로 벌리면 사진이 커지고, 커진 동안 한 손가락으로 끌면 옆 사진으로 넘어가거나 정보가 열리지 않고 사진만 옮겨져야 한다.
    /// 커진 채 누른 별은 보이는 사진에 붙고, 두 번 누르면 원래대로 돌아와 다시 넘길 수 있으며, 넘긴 사진은 원래 크기에서 시작한다
    func testPinchZoomHoldsPhoto() {
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        let photo = page("10장 중 2번째")
        let zoomed = app.buttons["확대한 사진"]
        capture("zoom-before")

        photo.pinch(withScale: 3, velocity: 3)
        XCTAssertTrue(zoomed.appears(within: 5))
        capture("zoom-pinched")

        // 옆으로 넘기는 손가락, 위로 쓸어 정보를 여는 손가락, 아래로 내려 닫는 손가락이 사진을 옮기기만 한다.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)))
        drag(from: 0.7, to: 0.3)
        drag(from: 0.3, to: 0.8)
        XCTAssertTrue(zoomed.exists)
        XCTAssertEqual(zoomed.value as? String, "10장 중 2번째")
        XCTAssertFalse(app.staticTexts["정보"].exists)
        capture("zoom-panned")

        app.buttons["즐겨찾기"].tap()
        XCTAssertTrue(app.buttons["즐겨찾기 해제"].appears(within: 5))
        zoomed.doubleTap()
        XCTAssertTrue(zoomed.disappears(within: 5))
        capture("zoom-reset")

        page("10장 중 2번째").swipeLeft()
        let next = page("10장 중 3번째")
        XCTAssertEqual(next.identifier, "사진")
        XCTAssertTrue(app.buttons["즐겨찾기"].exists, "커진 채 누른 별이 다른 사진에 붙었다")
        // 커진 사진을 원래보다 작게 오므리면 놓을 때 원래대로 돌아오고, 그 한 번으로는 화면이 닫히지 않아 넘길 수 있다.
        next.pinch(withScale: 3, velocity: 3)
        XCTAssertTrue(zoomed.appears(within: 5))
        zoomed.pinch(withScale: 0.2, velocity: -3)
        XCTAssertTrue(zoomed.disappears(within: 5))
        XCTAssertTrue(app.buttons["정보 보기"].exists, "커진 사진을 오므린 손가락에 화면이 닫혔다")
        next.swipeRight()
        XCTAssertTrue(app.buttons["즐겨찾기 해제"].appears(within: 5))
        page("10장 중 2번째")
    }

    /// 한 손가락이 먼저 닿아 아래, 위, 왼쪽으로 조금 움직인 뒤 둘째 손가락으로 벌려도 사진이 커지고, 그 뒤에도 넘기고 끌어 닫을 수 있어야 한다. 전에는 첫 손가락이 움직이는 사이
    /// 시작한 다른 손가락 동작에 벌리기가 떨어져 커지지 않았다. 오른쪽은 합성이 둘째 손가락을 닿자마자 한 번 떼는 사이 남은 한 손가락의
    /// 오른쪽 끌기를 iOS의 닫기가 받아 여기서 보지 못한다(`AppUITestCase.pinchAfterFirstFingerMoves`)
    func testPinchAfterFirstFingerMoves() {
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        let zoomed = app.buttons["확대한 사진"]
        for (name, lead) in [
            ("아래", CGVector(dx: 0, dy: 15)), ("위", CGVector(dx: 0, dy: -15)),
            ("왼쪽", CGVector(dx: -15, dy: 0)),
        ] {
            page("10장 중 2번째")
            pinchAfterFirstFingerMoves(lead)
            XCTAssertTrue(zoomed.appears(within: 3), "첫 손가락이 \(name)로 움직인 뒤 벌렸는데 커지지 않았다")
            XCTAssertEqual(zoomed.value as? String, "10장 중 2번째")
            XCTAssertFalse(app.buttons["정보 닫기"].exists)
            capture("pinch-after-\(name)")
            zoomed.doubleTap()
            XCTAssertTrue(zoomed.disappears(within: 5))
        }
        // 벌리는 동안 끈 장 넘기기와 iOS의 닫기가 벌리기가 끝난 뒤 다시 켜진다.
        let cell = app.buttons["사진, 2026.12.18 · 서울"]
        page("10장 중 2번째").swipeLeft()
        page("10장 중 3번째")
        drag(from: 0.4, to: 0.8)
        XCTAssertTrue(app.buttons["정보 보기"].disappears(within: 5), "벌린 뒤 끌어 내려도 닫히지 않았다")
        XCTAssertTrue(cell.appears(within: 5))
    }

    /// 사진만 보일 때 아래로 내리면 목록으로 돌아가야 한다. 넘겨서 다른 사진을 보다 내려도 목록으로 돌아가고,
    /// 조금만 내렸다 되돌리면 그 사진에 남아 별은 보이는 사진에 붙는다
    func testDragDownClosesPhoto() {
        app.launch()
        openInbox()
        let cell = app.buttons["사진, 2026.12.18 · 서울"]
        open("사진, 2026.12.18 · 서울")
        page("10장 중 2번째").swipeLeft()
        let next = page("10장 중 3번째")

        // 조금 내렸다가 제자리로 되돌리면 닫히지 않는다.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)),
            withVelocity: .slow, thenHoldForDuration: 0.3
        )
        XCTAssertTrue(app.buttons["정보 보기"].appears(within: 5))
        XCTAssertTrue(next.exists)
        app.buttons["즐겨찾기"].tap()
        XCTAssertTrue(app.buttons["즐겨찾기 해제"].appears(within: 5))
        capture("dismiss-cancelled")

        // 정보가 열린 채 정보 위에서 기본 높이 아래로 끌어 내리면 정보만 닫히고 사진 화면은 남는다.
        open("정보 보기")
        let info = app.descendants(matching: .any)["사진 정보"].firstMatch
        XCTAssertTrue(app.buttons["정보 닫기"].appears(within: 5))
        XCTAssertTrue(info.appears(within: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)),
            withVelocity: .slow, thenHoldForDuration: 0.2
        )
        XCTAssertTrue(app.buttons["정보 보기"].appears(within: 5), "정보 맨 위에서 아래로 끈 손가락에 사진 화면이 닫혔다")
        XCTAssertTrue(info.disappears(within: 5))
        page("10장 중 3번째")

        drag(from: 0.4, to: 0.8)
        XCTAssertTrue(app.buttons["정보 보기"].disappears(within: 5))
        XCTAssertTrue(cell.appears(within: 5))
        capture("dismiss-dragged")
        // 별은 넘겨서 보던 3번째 사진에 붙었다.
        open("사진, 2026.12.18 · 서울")
        XCTAssertTrue(app.buttons["즐겨찾기"].appears(within: 5))
        page("10장 중 2번째").swipeLeft()
        XCTAssertTrue(app.buttons["즐겨찾기 해제"].appears(within: 5))
    }

    /// 아래로 끄는 동안 사진이 손가락을 따라 작아지고, 되돌려 놓으면 그 사진에 남아야 한다.
    /// 빠르게 짧게 쓸거나 비스듬히 끌어 내려도 목록으로 돌아간다. 둘 다 전에는 아무 일이 없거나 옆 사진이 밀려 들어왔다
    func testDragDownShrinksAndCloses() {
        app.launch()
        openInbox()
        let cell = app.buttons["사진, 2026.12.18 · 서울"]
        open("사진, 2026.12.18 · 서울")
        page("10장 중 2번째")
        // 사진 띠의 왼쪽 끝. 화면 전체가 사진일 때는 사진 색이고, 줄어들면 뒤의 목록이 보인다.
        let edge = (x: CGFloat(0.01), y: CGFloat(0.45))
        let before = color(of: app.screenshot().image, x: edge.x, y: edge.y)
        let held = screenshotWhileDragging(through: [
            (0.5, 0.4, 0), (0.5, 0.45, 0.2), (0.5, 0.55, 0.6), (0.5, 0.65, 1.0), (0.5, 0.65, 2.4), (0.5, 0.5, 2.9), (0.5, 0.4, 3.3),
        ], liftAt: 3.5, at: 1.8)
        XCTAssertNotEqual(color(of: held, x: edge.x, y: edge.y), before, "끄는 동안 사진이 작아지지 않았다")
        XCTAssertTrue(app.buttons["정보 보기"].appears(within: 5), "되돌려 놓았는데 닫혔다")
        page("10장 중 2번째")

        // 짧고 빠르게 쓸기
        XCTAssertTrue(TouchSynthesis.perform([.init(
            moves: (0...8).map { (CGPoint(x: app.frame.width * 0.5, y: app.frame.height * (0.4 + 0.025 * CGFloat($0))), 0.015 * Double($0)) },
            liftAt: 0.13
        )]))
        XCTAssertTrue(cell.appears(within: 5), "빠르게 쓸었는데 닫히지 않았다")

        // 비스듬히 끌어 내리기
        open("사진, 2026.12.18 · 서울")
        page("10장 중 2번째")
        let size = app.frame.size
        XCTAssertTrue(TouchSynthesis.perform([.init(moves: [
            (CGPoint(x: size.width * 0.5, y: size.height * 0.4), 0), (CGPoint(x: size.width * 0.6, y: size.height * 0.48), 0.3),
            (CGPoint(x: size.width * 0.75, y: size.height * 0.65), 1.0), (CGPoint(x: size.width * 0.8, y: size.height * 0.7), 1.6),
        ], liftAt: 1.7)]))
        XCTAssertTrue(cell.appears(within: 5), "비스듬히 내렸는데 닫히지 않았다")
        capture("dismiss-diagonal")
    }

    /// 정보를 올린 데서 한 번 더 올리면 사진과 정보가 함께 올라가야 한다. 천천히 내리면 스크롤만 되돌아가 정보가 남고,
    /// 빠르게 내리면 얼마나 올려 봤든 정보가 닫혀 사진만 남으며, 그 한 번으로 목록까지 돌아가지 않는다
    func testInfoScrollsWithPhoto() {
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        let whole = page("10장 중 2번째").frame.height
        drag(from: 0.75, to: 0.25)
        assertText("정보")
        let photo = page("10장 중 2번째")
        let openTop = photo.frame.minY
        XCTAssertLessThan(photo.frame.height, whole / 2)
        capture("info-default")
        // 정보를 화면보다 길게 한다.
        open("EXIF 원문")

        // 정보 위에서 한 번 더 올리면 사진도 함께 올라간다.
        slowDrag(from: 0.8, to: 0.45)
        XCTAssertLessThan(photo.frame.minY, openTop - 100, "정보만 스크롤되고 사진은 그대로였다")
        let scrolledTop = photo.frame.minY
        capture("info-scrolled")

        // 천천히 조금 내리면 그만큼 되돌아가고 정보는 그대로 열려 있다.
        slowDrag(from: 0.45, to: 0.55)
        XCTAssertTrue(app.buttons["정보 닫기"].exists)
        XCTAssertGreaterThan(photo.frame.minY, scrolledTop + 30)
        XCTAssertLessThan(photo.frame.minY, openTop)
        capture("info-scrolled-back")

        // 빠르게 내리면 정보가 닫혀 사진만 남고 사진 화면은 그대로다.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).press(
            forDuration: 0.01, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)),
            withVelocity: 3_000, thenHoldForDuration: 0
        )
        XCTAssertTrue(app.buttons["정보 보기"].appears(within: 5))
        XCTAssertTrue(app.staticTexts["정보"].disappears(within: 5))
        XCTAssertGreaterThan(page("10장 중 2번째").frame.height, whole * 0.9)
        // 목록의 칸은 사진 화면 뒤에도 남아 있어, 사진 화면의 버튼이 남는지로 본다.
        XCTAssertFalse(app.buttons["정보 보기"].disappears(within: 1), "정보를 닫는 손가락에 목록으로 돌아갔다")
        capture("info-flicked-closed")
    }

    /// 삭제를 누르면 버튼 위에 작은 확인 창이 뜨고, 확인하면 다음 사진으로 넘어가며 알림이 아래 막대 위에 뜬다.
    /// 연달아 두 장을 지운 뒤 하나를 되돌려도 보던 사진은 그대로이고, 목록으로 돌아가면 보던 사진의 칸이 있어야 한다
    func testDeleteTwiceThenUndo() {
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        page("10장 중 2번째")

        let trash = app.buttons["이 사진 삭제"]
        trash.tap()
        let confirm = app.buttons["사진 1장 삭제"]
        XCTAssertTrue(confirm.appears(within: 5))
        assertText("사진 1장을 휴지통으로 보내요. 30일 동안 되돌릴 수 있어요.")
        capture("trash-confirm")
        // 시트가 아니라 삭제 버튼 곁의 작은 창이다. 화면 폭을 다 쓰지 않고 아래쪽 버튼 가까이에 있다.
        XCTAssertLessThan(confirm.frame.width, app.frame.width * 0.9, "확인 창이 화면 폭을 다 쓰는 시트로 떴다")
        XCTAssertGreaterThan(confirm.frame.minY, app.frame.height / 2, "확인 창이 화면 아래쪽 버튼 곁에 붙지 않았다")
        confirm.tap()
        for frame in 0..<4 { capture("trash-vanishing-\(frame)") }

        // 다음 사진이 들어오고 되돌리기 알림이 뜬다.
        XCTAssertTrue(page("9장 중 2번째").label.hasPrefix("라이브 포토"))
        assertText("사진 1장을 휴지통으로 보냈어요")
        let notice = app.staticTexts["사진 1장을 휴지통으로 보냈어요"].firstMatch
        XCTAssertLessThan(notice.frame.maxY, trash.frame.minY, "알림이 사진 화면의 아래 막대 위에 뜨지 않았다")
        capture("trash-next")

        trash.tap()
        XCTAssertTrue(confirm.appears(within: 5))
        confirm.tap()
        let shown = page("8장 중 2번째")
        XCTAssertTrue(shown.label.hasPrefix("동영상"))
        capture("trash-twice")

        // 마지막에 지운 라이브 포토를 되돌린다. 보던 동영상은 그대로이고 앞에 한 장이 돌아와 세 번째가 된다.
        app.buttons["되돌리기"].firstMatch.tap()
        let restore = app.buttons["휴지통에서 꺼내기"]
        if restore.appears(within: 2) {
            restore.tap()
        } else {
            let undo = app.buttons.matching(identifier: "되돌리기").allElementsBoundByIndex.last
            XCTAssertNotNil(undo)
            undo?.tap()
        }
        XCTAssertTrue(page("9장 중 3번째").label.hasPrefix("동영상"))
        capture("trash-undone")

        // 아래로 내려 목록으로 돌아간다. 처음 지운 칸은 없고, 보던 동영상과 되돌린 사진의 칸은 있다.
        drag(from: 0.4, to: 0.8)
        XCTAssertTrue(app.buttons["이 사진 삭제"].disappears(within: 5))
        XCTAssertTrue(app.buttons["사진, 2026.12.18 · 서울"].disappears(within: 5))
        XCTAssertEqual(photoButtons.count, 9)
        capture("trash-back-to-grid")
    }

    /// 지우기가 실패하면 지운 사진이 제자리로 돌아오고, 아래 막대 위 알림에 이유와 다시 시도가 떠야 한다. 다시 시도하면 지워진다
    func testTrashFailureOffersRetryAboveBar() {
        app.launchEnvironment["MOCK_FAILED_EDITS"] = "1"
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        page("10장 중 2번째")
        capture("trash-failure-before")

        let trash = app.buttons["이 사진 삭제"]
        trash.tap()
        let confirm = app.buttons["사진 1장 삭제"]
        XCTAssertTrue(confirm.appears(within: 5))
        confirm.tap()

        assertText("사진 1장을 삭제하지 못했어요")
        page("10장 중 2번째")
        let retry = app.buttons["다시 시도"].firstMatch
        XCTAssertTrue(retry.exists)
        XCTAssertLessThan(retry.frame.maxY, trash.frame.minY, "알림이 사진 화면의 아래 막대 위에 뜨지 않았다")
        capture("trash-failure-notice")

        retry.tap()
        page("9장 중 2번째")
        assertText("사진 1장을 휴지통으로 보냈어요")
        capture("trash-failure-retried")
    }

    /// 짧게 튕겨 올려도 정보가 열리고, i로 닫은 직후 다시 끌어 올리면 화면이 닫히지 않고 정보가 열려야 한다.
    /// 움직이는 중에 잡는 순간은 XCUITest가 명령 사이에 쉬는 시간 때문에 맞출 수 없어, 그 자리와 빠르기는 `PhotoTrashTests`가 본다
    func testInfoFlickAndRegrab() {
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        let whole = page("10장 중 2번째").frame.height

        // 빠르게 튕겨 올리면 짧게 끌어도 열린다.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).press(
            forDuration: 0.01, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
            withVelocity: 2_000, thenHoldForDuration: 0
        )
        assertText("정보")
        XCTAssertTrue(app.buttons["정보 닫기"].appears(within: 5))
        capture("info-flicked-open")

        // i로 닫은 바로 뒤에 위로 끌면 다시 열린다.
        app.buttons["정보 닫기"].tap()
        drag(from: 0.75, to: 0.25)
        XCTAssertTrue(app.buttons["정보 닫기"].appears(within: 5))
        XCTAssertLessThan(page("10장 중 2번째").frame.height, whole / 2)
        capture("info-caught")

        app.buttons["정보 닫기"].tap()
        XCTAssertTrue(app.staticTexts["정보"].disappears(within: 5))
        XCTAssertGreaterThan(page("10장 중 2번째").frame.height, whole * 0.9)
    }

    /// 사진만 보이고 원래 크기일 때 오므리면 목록으로 돌아가야 한다. 뒤로 버튼과 왼쪽 끝에서 쓸기로도 그대로 돌아간다
    func testPinchClosesPhoto() {
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        back(to: "받은 편지함")
        open("사진, 2026.12.18 · 서울")
        page("10장 중 2번째")
        swipeFromLeftEdge()
        XCTAssertTrue(app.buttons["정보 보기"].disappears(within: 5))
        open("사진, 2026.12.18 · 서울")
        page("10장 중 2번째").pinch(withScale: 0.6, velocity: -1)
        XCTAssertTrue(app.buttons["정보 보기"].disappears(within: 5))
        XCTAssertTrue(app.buttons["사진, 2026.12.18 · 서울"].appears(within: 5))
        capture("dismiss-pinched")
    }

    /// 보던 사진의 날짜를 바꿔 위쪽에 새 날짜가 생겼을 때, 돌아온 그리드에서 다른 사진은 제자리에 있어야 한다.
    /// 첫 저장이 실패해도 고른 날짜로 다시 저장할 수 있고, 폰이 다른 시간대에 있어도 고른 날짜로 바뀐다
    func testGridKeepsPlaceAfterDateChange() {
        // 사진의 12월 18일 낮이 이 시간대로는 19일이라, 폰의 시간대로 고르면 하루 어긋난다.
        app.launchEnvironment.merge(["MOCK_FAILED_EDITS": "1", "TZ": "Pacific/Kiritimati"]) { _, new in new }
        app.launch()
        openInbox()
        let neighbor = app.buttons["동영상, 2026.12.16 · 여의도, 12분 34초"]
        XCTAssertTrue(app.buttons["전체"].appears(within: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.65)), withVelocity: .slow, thenHoldForDuration: 0.5)
        let place = neighbor.frame.minY
        capture("place-before")

        open("사진, 2026.12.18 · 서울")
        open("정보 보기")
        open("날짜 바꾸기")
        let save = app.buttons["이 날짜로 바꾸기"]
        XCTAssertTrue(save.appears(within: 5))
        XCTAssertFalse(save.isEnabled)
        let day = app.datePickers.firstMatch.buttons.matching(NSPredicate(format: "label CONTAINS ' 25일'")).firstMatch
        day.tap()
        save.tap()
        assertText("날짜를 바꾸지 못했어요. 다시 시도해 주세요")
        XCTAssertTrue(day.isSelected)
        capture("date-failed")
        save.tap()
        assertText("찍은 날, 2026.12.25")
        assertText("파일 날짜 2026.12.18")
        back(to: "받은 편지함")
        XCTAssertTrue(neighbor.appears(within: 5))
        // 돌아온 뒤 다시 읽기가 끝나도 밀리지 않는지 본다. 끝난 것을 화면에서 알 방법은 없다.
        Thread.sleep(forTimeInterval: 1)
        capture("place-after")
        XCTAssertEqual(neighbor.frame.minY, place, accuracy: 1)
        app.swipeDown()
        app.swipeDown()
        assertText("2026.12.25 금, 서울")
    }

    /// 글자 크기를 가장 크게 했을 때도, 한 장과 롤 전체의 날짜와 시간을 바꾸고 되돌리며 정보를 끝까지 읽을 수 있어야 한다
    func testLargestTextSize() {
        app.launchArguments = Self.largestText
        app.launch()
        XCTAssertTrue(app.buttons["검색"].appears(within: 5))
        scrollTo(app.buttons["즐겨찾기, 7장"])
        app.buttons["즐겨찾기, 7장"].tap()
        open("필름 사진, 2026.10.02 · 애월, 즐겨찾기")
        open("정보 보기")
        assertText("정보")
        capture("largest-photo")
        let info = app.scrollViews["사진 화면"]

        showWhole(app.buttons["날짜 바꾸기"], in: info)
        app.buttons["날짜 바꾸기"].tap()
        let save = app.buttons["이 날짜로 바꾸기"]
        XCTAssertTrue(save.appears(within: 5))
        capture("largest-date-sheet")
        // 닫기 버튼은 44pt 한 줄이라, 제목이 두 줄로 꺾이면 그 두 배쯤 된다.
        XCTAssertLessThan(
            app.staticTexts["날짜 바꾸기"].frame.height, app.buttons["닫기"].frame.height * 1.5, "제목이 두 줄로 꺾였다"
        )
        let revert = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '파일 날짜로 되돌리기'")).firstMatch
        for _ in 0..<5 where !app.frame.contains(revert.frame) { app.swipeUp() }
        XCTAssertTrue(app.frame.contains(revert.frame))
        // 잘리지 않고 두 줄로 나오면 한 줄인 버튼보다 훨씬 높다.
        XCTAssertGreaterThan(revert.frame.height, save.frame.height * 1.5)
        capture("largest-date-sheet-bottom")
        revert.tap()
        assertText("찍은 날, 2026.11.20")

        showWhole(app.buttons["롤 7장 전부 바꾸기"], in: info)
        capture("largest-photo-roll")
        app.buttons["롤 7장 전부 바꾸기"].tap()
        let day = app.datePickers.firstMatch.buttons.matching(NSPredicate(format: "label CONTAINS ' 25일'")).firstMatch
        XCTAssertTrue(day.appears(within: 5))
        scrollTo(day)
        day.tap()
        scrollTo(app.buttons["이 날짜로 바꾸기"])
        app.buttons["이 날짜로 바꾸기"].tap()
        XCTAssertTrue(app.buttons["7장 모두 바꾸기"].appears(within: 5))
        capture("largest-roll-confirm")
        app.buttons["7장 모두 바꾸기"].tap()
        assertText("찍은 날, 2026.11.25")
        showWhole(app.buttons["롤 7장 되돌리기"], in: info)
        capture("largest-roll-changed")
        app.buttons["롤 7장 되돌리기"].tap()
        XCTAssertTrue(app.buttons["7장 모두 되돌리기"].appears(within: 5))
        capture("largest-roll-undo")
        app.buttons["7장 모두 되돌리기"].tap()
        // 파일 날짜가 아니라 바로 전에 보이던 날짜로 돌아간다.
        assertText("찍은 날, 2026.11.20")
        XCTAssertTrue(app.buttons["롤 7장 되돌리기"].disappears(within: 5))

        // 좁은 폰에서는 버튼이 이미 위로 지나가 있다. showWhole은 아래쪽만 찾는다.
        info.swipeDown()
        showWhole(app.buttons["롤 7장 전부 바꾸기"], in: info)
        app.buttons["롤 7장 전부 바꾸기"].tap()
        XCTAssertTrue(app.buttons["시간 밀기"].appears(within: 5))
        scrollTo(app.buttons["시간 밀기"])
        app.buttons["시간 밀기"].tap()
        let hours = app.buttons.matching(NSPredicate(format: "label CONTAINS '0시간' OR value CONTAINS '0시간'")).firstMatch
        XCTAssertTrue(hours.appears(within: 5))
        hours.tap()
        let tenHours = app.buttons["10시간"]
        for _ in 0..<5 where !tenHours.isHittable { app.swipeUp() }
        tenHours.tap()
        capture("largest-shift-sheet")
        scrollTo(app.buttons["이만큼 밀기"])
        app.buttons["이만큼 밀기"].tap()
        XCTAssertTrue(app.buttons["7장 모두 밀기"].appears(within: 5))
        // 시트를 쓸어 올리는 동안 고른 시간이 바뀌지 않는다.
        assertText("롤 07의 사진 7장을 모두 +10시간 밀어요. 사진 사이의 간격과 순서는 그대로예요")
        capture("largest-shift-confirm")
        scrollTo(app.buttons["7장 모두 밀기"])
        app.buttons["7장 모두 밀기"].tap()
        assertText("찍은 날, 2026.11.21")
        showWhole(app.buttons["롤 7장 되돌리기"], in: info)
        capture("largest-shift-changed")

        for label in ["태그 추가", "링크 추가"] {
            showWhole(app.buttons[label], in: info)
            capture("largest-photo-\(label)")
        }
        scrollTo(app.staticTexts["EXIF 원문, 없음"], in: info)
        capture("largest-photo-bottom")
    }

    /// 화면 가운데 세로줄에서 위아래로 끈다. 자리는 화면 높이의 비율이다.
    /// 끝난 기준(docs/PHOTO_EDIT.md 7절 조각 3): 넘긴 뒤 편집해도 보이는 사진에 저장한다. 편집 화면은 들어올 때의 사진만 고치고,
    /// 저장한 뒤에는 되돌리기 알림이 뜨고 정보에 편집한 내용이 보이며, 앞 사진은 그대로다
    func testEditSavesToShownPhotoAfterSwipe() {
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        page("10장 중 2번째").swipeLeft()
        page("10장 중 3번째")

        open("편집")
        let done = app.buttons["완료"]
        XCTAssertTrue(done.appears(within: 5))
        XCTAssertFalse(app.buttons["원래대로"].exists)
        capture("edit-first")

        // 오른쪽 변을 안쪽으로 끌어 자른다. 이 목데이터 사진은 가로라 틀의 오른쪽 변이 캔버스 끝에서 여백(28pt)만큼 안에 있다.
        let box = app.otherElements["자르는 틀"].firstMatch
        XCTAssertTrue(box.appears(within: 5))
        XCTAssertEqual(box.value as? String, "가로 100%, 세로 100%")
        let canvas = app.otherElements["자르기"].firstMatch
        let edge = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: canvas.frame.width - 28, dy: 0))
        edge.press(forDuration: 0.1, thenDragTo: edge.withOffset(CGVector(dx: -100, dy: 0)))
        XCTAssertTrue(app.buttons["원래대로"].appears(within: 5))
        capture("edit-cropping")

        app.buttons["90도 돌리기"].tap()
        // 돌아가는 움직임(0.35초)이 끝난 모습을 남긴다.
        Thread.sleep(forTimeInterval: 0.6)
        capture("edit-rotated")

        // 바꾼 것이 있으면 이 사진에 적용할지 새 사진으로 저장할지 묻는다(조각 6).
        done.tap()
        let apply = app.buttons["이 사진에 적용"]
        XCTAssertTrue(apply.appears(within: 5))
        capture("edit-save-choice")
        apply.tap()
        XCTAssertTrue(done.disappears(within: 5))
        assertText("사진을 편집했어요")
        page("10장 중 3번째")
        capture("photo-after-edit")

        open("정보 보기")
        assertText(Self.inboxFiles[2])
        assertText("90° 돌림, 자름")

        // 앞 사진은 편집되지 않았다.
        page("10장 중 3번째").swipeRight()
        page("10장 중 2번째")
        assertText(Self.inboxFiles[1])
        XCTAssertFalse(app.staticTexts["90° 돌림, 자름"].exists)
    }

    /// 사진 편집 화면(전체 화면)을 열고 닫은 뒤에도 옮기기가 서버로 가야 한다. 전에는 편집 화면이 덮을 때 탭 화면의
    /// `onDisappear`가 뒤에서 보내는 줄(`BatchSender`)을 멈춰, 그 뒤의 옮기기가 알림 없이 버려질 수 있었다
    func testMoveAfterClosingPhotoEdit() {
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        page("10장 중 2번째")
        open("편집")
        XCTAssertTrue(app.buttons["완료"].appears(within: 5))
        open("취소")
        XCTAssertTrue(app.buttons["완료"].disappears(within: 5))
        back(to: "받은 편지함")

        open("선택")
        open("사진, 2026.12.18 · 서울")
        open("고른 사진 이동")
        open("간직, 6장")
        capture("move-after-edit-sheet")
        open("간직으로 1장 옮기기")
        assertText("사진 1장을 간직 폴더로 옮겼어요")
        XCTAssertTrue(app.buttons["사진, 2026.12.18 · 서울"].disappears(within: 5))
        capture("move-after-edit-done")
    }

    /// 저장 직전에 다른 기기가 먼저 고쳤으면 덮을지 묻고, 알림의 "그래도 저장"을 누르면 정말 저장되어 화면이 닫혀야 한다.
    /// 알림이 닫히며 상태가 먼저 돌아가는 길이라 세션을 직접 부르는 시험으로는 잡히지 않는다
    func testSaveAnywayFromConflictAlertSaves() {
        app.launchEnvironment["MOCK_EDIT_CONFLICTS"] = "1"
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        page("10장 중 2번째")

        open("편집")
        let done = app.buttons["완료"]
        XCTAssertTrue(done.appears(within: 5))
        app.buttons["90도 돌리기"].tap()
        done.tap()
        open("이 사진에 적용")

        let saveAnyway = app.buttons["그래도 저장"]
        XCTAssertTrue(saveAnyway.appears(within: 5))
        capture("edit-conflict")
        saveAnyway.tap()
        XCTAssertTrue(done.disappears(within: 5), "그래도 저장 뒤 편집 화면이 남아 있다")
        assertText("사진을 편집했어요")

        // 다른 기기의 반전을 덮고 이 화면의 돌리기만 남았다.
        open("정보 보기")
        assertText(Self.inboxFiles[1])
        assertText("90° 돌림")
    }

    /// 끝난 기준(docs/PHOTO_EDIT.md 7절 조각 4): 조정 탭에서 항목을 골라 눈금자로 밀면 사진의 색이 바뀌고, 자르기와 오가도
    /// 값이 남으며, 완료하면 정보에 색 보정이 적힌다. 받은 편지함의 6번째 사진은 색이 보이는 무늬 그림이다(`colorChartId`).
    func testColorAdjustKeepsValuesAndSaves() {
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        for position in 2..<6 {
            page("10장 중 \(position)번째").swipeLeft()
        }
        page("10장 중 6번째")

        open("편집")
        let done = app.buttons["완료"]
        XCTAssertTrue(done.appears(within: 5))
        capture("color-before")

        app.buttons["조정"].tap()
        let ruler = app.descendants(matching: .any)["눈금자"].firstMatch
        XCTAssertTrue(ruler.appears(within: 5))
        XCTAssertEqual(ruler.value as? String, "밝기 0")
        capture("color-adjust-tab")

        // 눈금자를 왼쪽으로 밀면 값이 오른다. 값 1이 3pt라 150pt는 50 안팎이다.
        app.buttons["채도"].tap()
        let middle = ruler.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: -150, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.2)
        let saturation = ruler.value as? String
        XCTAssertNotEqual(saturation, "채도 0")
        XCTAssertTrue(app.buttons["원래대로"].appears(within: 5))

        app.buttons["따뜻함"].tap()
        middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: -120, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertNotEqual(ruler.value as? String, "따뜻함 0")
        Thread.sleep(forTimeInterval: 0.3)
        capture("color-after")

        // 자르기로 갔다 와도 값이 남는다. 자르기 탭의 사진에도 색이 입혀져 있다.
        app.buttons["자르기"].tap()
        XCTAssertTrue(app.otherElements["자르는 틀"].firstMatch.appears(within: 5))
        capture("color-crop-tab")
        app.buttons["조정"].tap()
        app.buttons["채도"].tap()
        XCTAssertEqual(ruler.value as? String, saturation)

        done.tap()
        open("이 사진에 적용")
        XCTAssertTrue(done.disappears(within: 5))
        assertText("사진을 편집했어요")
        page("10장 중 6번째")
        Thread.sleep(forTimeInterval: 0.5)
        capture("color-photo-after-save")
        open("정보 보기")
        assertText("색 보정")
    }

    /// 끝난 기준(docs/PHOTO_EDIT.md 7절 조각 8): 동영상 편집에서 필름 줄의 앞 손잡이를 끌어 길이를 줄이고 "이 동영상에 적용"을 고르면,
    /// 사진 화면의 길이 표시와 정보가 자른 길이다. 받은 편지함의 동영상은 서버 길이가 12분 34초인데 목 파일은 30초라,
    /// 둘 중 짧은 쪽(파일)까지만 고르는 길도 함께 지난다.
    func testVideoTrimAppliesShorterLength() {
        app.launch()
        openInbox()
        let video = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '동영상, '")).firstMatch
        XCTAssertTrue(video.appears(within: 5))
        video.tap()

        open("편집")
        let start = app.descendants(matching: .any).matching(identifier: "길이 시작").firstMatch
        XCTAssertTrue(start.appears(within: 30), "원본을 받아 필름 줄이 나온다")
        XCTAssertFalse(app.buttons["원래대로"].exists)
        XCTAssertFalse(app.buttons["조정"].exists, "동영상에는 색 보정이 없다")
        Thread.sleep(forTimeInterval: 0.5)
        capture("video-trim-before")

        let handle = start.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        handle.press(forDuration: 0.1, thenDragTo: handle.withOffset(CGVector(dx: 110, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(app.buttons["원래대로"].appears(within: 5))
        Thread.sleep(forTimeInterval: 0.5)
        capture("video-trim-dragged")

        // 자르기 탭에는 각도 눈금자가 없다.
        app.buttons["자르기"].tap()
        XCTAssertTrue(app.buttons["90도 돌리기"].appears(within: 5))
        XCTAssertFalse(app.descendants(matching: .any)["눈금자"].exists)
        app.buttons["동영상"].tap()

        let done = app.buttons["완료"]
        done.tap()
        let apply = app.buttons["이 동영상에 적용"]
        XCTAssertTrue(apply.appears(within: 5))
        XCTAssertTrue(app.buttons["새 동영상으로 저장"].exists)
        capture("video-save-choice")
        apply.tap()
        XCTAssertTrue(done.disappears(within: 10))
        assertText("사진을 편집했어요")
        Thread.sleep(forTimeInterval: 0.5)
        capture("video-after-trim")

        open("정보 보기")
        let summary = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '길이 0:'")).firstMatch
        XCTAssertTrue(summary.appears(within: 5), "정보에 자른 길이가 적힌다")
        XCTAssertNotEqual(summary.label, "길이 0:30")
        capture("video-info-after-trim")
    }

    /// 동영상 장에서 가운데 버튼으로 틀고 멈춘다. 진행 막대를 끄는 동안은 장이 넘어가지 않고,
    /// 옆 장으로 넘겼다 돌아오면 앞 영상은 놓여 처음 모습(재생 버튼만)이어야 한다
    func testVideoPlayPauseSwipe() {
        app.launch()
        openInbox()
        let video = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '동영상, '")).firstMatch
        XCTAssertTrue(video.appears(within: 5))
        video.tap()
        var position = ""
        XCTAssertTrue(waitUntil(timeout: 8) {
            let pages = app.buttons.matching(NSPredicate(format: "value BEGINSWITH '10장 중'")).allElementsBoundByIndex
            position = pages.first { abs($0.frame.minX) < 0.5 }?.value as? String ?? ""
            return !position.isEmpty
        })

        let play = app.buttons["동영상 재생"]
        let bar = app.sliders["동영상 진행 막대"]
        XCTAssertTrue(play.appears(within: 5))
        XCTAssertEqual(play.label, "재생")
        XCTAssertFalse(bar.exists, "누르기 전에는 받지 않고 막대도 없다")
        capture("video-before-play")

        play.tap()
        // 틀면 3초 뒤 컨트롤이 숨으니 나오자마자 본다.
        XCTAssertTrue(waitUntil(timeout: 30) { play.exists && play.label == "일시 정지" && bar.exists })
        capture("video-playing")
        let before = bar.value as? String ?? ""

        // 막대를 오른쪽으로 끄는 동안 장이 넘어가지 않는다.
        let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
        start.press(forDuration: 0.2, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.3)
        page(position)
        XCTAssertTrue(waitUntil(timeout: 3) { !bar.exists || (bar.value as? String ?? "") != before }, "끈 자리로 옮겨진다")

        // 숨었으면 영상을 눌러 컨트롤을 다시 띄우고 멈춘다.
        if !(play.exists && bar.exists) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
        XCTAssertTrue(play.appears(within: 3))
        if play.label == "일시 정지" { play.tap() }
        XCTAssertTrue(waitUntil(timeout: 3) { play.label == "재생" })
        Thread.sleep(forTimeInterval: 0.3)
        capture("video-paused")

        // 옆 장으로 넘겼다 돌아오면 앞 영상은 놓였다.
        let index = Int(position.split(separator: " ").last?.filter(\.isNumber) ?? "") ?? 1
        let neighbor = index < 10 ? index + 1 : index - 1
        let shown = page(position)
        if index < 10 { shown.swipeLeft() } else { shown.swipeRight() }
        page("10장 중 \(neighbor)번째")
        XCTAssertFalse(bar.exists, "넘긴 장에는 앞 영상의 막대가 없다")
        capture("video-swiped")
        if index < 10 { page("10장 중 \(neighbor)번째").swipeRight() } else { page("10장 중 \(neighbor)번째").swipeLeft() }
        page(position)
        XCTAssertTrue(play.appears(within: 5))
        XCTAssertEqual(play.label, "재생")
        XCTAssertFalse(bar.exists, "돌아오면 처음부터 다시 누른다")
    }

    /// 글자가 있는 사진에서 글자를 꾹 누르면 고르고 복사할 수 있고, 사진 화면의 다른 손짓(넘기기, 두 번 눌러 키우기,
    /// 위로 올려 정보, 아래로 내려 목록)은 글자 위에서 시작해도 그대로여야 한다
    func testLiveTextKeepsGestures() {
        app.launch()
        openInbox()
        photoButtons.element(boundBy: 9).tap()
        let photo = page("10장 중 10번째")
        // 받은 편지함의 마지막 사진(목데이터 photo-09)은 가로 사진 위쪽에 네 줄의 글자가 있다.
        // 첫 줄 왼쪽의 "카페". 오른쪽의 "10:00 - 22:00"은 시간이라 누르면 캘린더 메뉴가 나온다.
        let firstLine = textPoint(in: photo, imageAspect: 4032.0 / 3024, x: 0.3, y: 0.17)
        Thread.sleep(forTimeInterval: 2)
        capture("live-text-ready")

        firstLine.press(forDuration: 1.2)
        XCTAssertTrue(app.descendants(matching: .any)["복사하기"].firstMatch.appears(within: 5))
        capture("live-text-selected")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()

        // 글자 위에서 시작한 손짓도 사진 화면이 받는다.
        firstLine.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.3)))
        page("10장 중 9번째")
        page("10장 중 9번째").swipeLeft()
        let last = page("10장 중 10번째")
        let line = textPoint(in: last, imageAspect: 4032.0 / 3024, y: 0.17)
        line.doubleTap()
        XCTAssertTrue(app.buttons["확대한 사진"].appears(within: 5))
        capture("live-text-zoomed")
        app.buttons["확대한 사진"].doubleTap()
        XCTAssertTrue(app.buttons["확대한 사진"].disappears(within: 5))
        // 마지막 줄(링크)에서 위로 튕긴다.
        textPoint(in: last, imageAspect: 4032.0 / 3024, y: 0.43).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)),
            withVelocity: .fast, thenHoldForDuration: 0
        )
        assertText("정보")
        capture("live-text-info")
        drag(from: 0.18, to: 0.7)
        XCTAssertTrue(app.staticTexts["정보"].disappears(within: 5))
        textPoint(in: page("10장 중 10번째"), imageAspect: 4032.0 / 3024, y: 0.17)
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        XCTAssertTrue(photoButtons.element(boundBy: 9).appears(within: 5))

        // 돌리고 자른 사진(7번째)도 편집한 그림에서 읽어 글자 자리가 그림과 맞는다.
        photoButtons.element(boundBy: 6).tap()
        page("10장 중 7번째")
        Thread.sleep(forTimeInterval: 2)
        capture("live-text-edited")
        // 글자 위에서 옆으로 쓸어도 장이 넘어간다.
        let edited = page("10장 중 7번째")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: edited.frame.width * 0.75, dy: edited.frame.midY))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.45)))
        // 라이브 포토(3번째)는 글자가 없는 곳을 길게 누르면 그대로 재생한다.
        page("10장 중 8번째")
        back(to: "받은 편지함")
        photoButtons.element(boundBy: 2).tap()
        let live = page("10장 중 3번째")
        Thread.sleep(forTimeInterval: 2)
        capture("live-text-live-photo")
        live.press(forDuration: 1)
    }

    /// 화면 폭에 맞춘 사진에서 왼쪽에서 `x`, 위에서 `y`만큼 들어온 점(사진 크기의 비율).
    private func textPoint(in page: XCUIElement, imageAspect: CGFloat, x: CGFloat = 0.5, y: CGFloat) -> XCUICoordinate {
        let height = page.frame.width / imageAspect
        let top = page.frame.midY - height / 2
        return app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: page.frame.minX + page.frame.width * x, dy: top + height * y))
    }

    private func drag(from: CGFloat, to: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)))
    }

    /// 천천히 끌고 멈췄다 놓아, 놓을 때 미끄러지거나 튕기지 않는다.
    private func slowDrag(from: CGFloat, to: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)),
            withVelocity: .slow, thenHoldForDuration: 0.3
        )
    }

    /// 잘린 데 없이 다 보일 때까지 조금씩 올린다.
    private func showWhole(_ element: XCUIElement, in scroll: XCUIElement) {
        func isWhole() -> Bool { scroll.frame.contains(element.frame) && element.frame.maxY <= bottomBarTop }
        for _ in 0..<12 where !isWhole() {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.8)).press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.6)),
                withVelocity: .default, thenHoldForDuration: 0.2
            )
        }
        XCTAssertTrue(isWhole(), element.label)
    }

    /// 정보에 적힌 파일 이름과 용량.
    private var fileText: String {
        app.staticTexts.matching(NSPredicate(format: "label MATCHES '.+\\\\.(HEIC|MOV|PNG|jpg) · .+'")).firstMatch.label
    }

    /// 화면 한가운데에 멈춘 사진이 열 장 중 몇 번째인지. 0부터 센다.
    private var shownIndex: Int? {
        let pages = app.buttons.matching(NSPredicate(format: "value BEGINSWITH '10장 중 '")).allElementsBoundByIndex
        let shown = pages.first { abs($0.frame.minX) < 1 }?.value as? String
        return (1...10).first { shown == "10장 중 \($0)번째" }.map { $0 - 1 }
    }
}

