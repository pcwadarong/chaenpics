import XCTest

@MainActor
final class PhotoScreenUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// 사진을 눌렀을 때, 시안의 정보가 순서대로 보이고 누르는 요소는 44pt 이상이어야 한다
    func testInfoFollowsMockup() {
        app.launch()
        openDay1()
        open(Self.film)

        XCTAssertTrue(app.staticTexts["roll07_14.jpg · 4.8MB"].waitForExistence(timeout: 5))
        capture("info")
        let order = [
            app.staticTexts["정보"], app.staticTexts["찍은 날, 2026.10.02"], app.buttons["날짜 바꾸기"],
            app.staticTexts["엄마"], app.staticTexts["메모"], app.staticTexts["링크"], app.buttons["링크 추가"],
            app.staticTexts["Portra 400 · 롤 07"],
        ]
        for (above, below) in zip(order, order.dropFirst()) {
            XCTAssertTrue(below.exists, below.debugDescription)
            XCTAssertLessThan(above.frame.midY, below.frame.midY, below.label)
        }
        XCTAssertTrue(app.staticTexts["파일 날짜 2026.11.20"].exists)
        for label in ["1일차 화면으로 돌아가기", "즐겨찾기", "날짜 바꾸기", "롤 7장 전부 바꾸기", "태그 추가", "링크 추가"] {
            let frame = app.buttons[label].frame
            XCTAssertGreaterThanOrEqual(frame.height.rounded(), 44, label)
            XCTAssertGreaterThanOrEqual(frame.width.rounded(), 44, label)
        }
        for label in ["롤 7장 전부 바꾸기", "태그 추가", "링크 추가"] {
            XCTAssertFalse(app.buttons[label].isEnabled, label)
        }
        for text in ["폴더 여행, 2026.10 제주, 1일차", "출처, 필름 스캔", "크기, 3637 × 2433", "위치, 애월", "EXIF 원문, 없음"] {
            scrollTo(app.staticTexts[text])
        }
        capture("info-bottom")
    }

    /// 좌우로 넘겼을 때, 들어온 그리드의 순서를 따르고 끝에서는 더 넘어가지 않아야 한다
    func testSwipeFollowsGridOrder() {
        app.launch()
        openDay1()
        XCTAssertTrue(photoButtons.firstMatch.waitForExistence(timeout: 5))
        // 작은 화면에서는 아래쪽 칸이 아직 만들어지지 않아, 위에서 본 앞쪽과 끝까지 내려서 본 뒤쪽으로 나눠 읽는다.
        let first = photoButtons.allElementsBoundByIndex.map(\.label)
        app.swipeUp()
        app.swipeUp()
        let last = photoButtons.allElementsBoundByIndex.map(\.label)
        XCTAssertGreaterThanOrEqual(first.count + last.count, 12)
        app.swipeDown()
        app.swipeDown()
        photoButtons.firstMatch.tap()

        for index in 0..<12 {
            let photo = page("12장 중 \(index + 1)번째")
            if index < first.count { XCTAssertEqual(photo.label, spoken(first[index])) }
            let lastIndex = index - (12 - last.count)
            if lastIndex >= 0 { XCTAssertEqual(photo.label, spoken(last[lastIndex])) }
            photo.swipeLeft()
        }
        page("12장 중 12번째").swipeRight()
        page("12장 중 11번째")
    }

    /// 큰 사진이 늦게 읽힐 때 이어서 빠르게 넘겨도, 보이는 사진과 정보가 같고 누른 별은 그 사진에 저장되어야 한다
    func testRapidSwipesKeepPhotoAndInfoTogether() {
        app.launchEnvironment = ["MOCK_DELAY": "0.3", "MOCK_LARGE_THUMBNAIL_DELAY": "0.3"]
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        page("10장 중 2번째").swipeRight()
        // 천천히 넘기며 몇 번째 사진의 파일 이름이 무엇인지 적어 둔다.
        var fileTexts: [String] = []
        for index in 1...10 {
            page("10장 중 \(index)번째")
            Thread.sleep(forTimeInterval: 1)
            fileTexts.append(fileText)
            if index < 10 { page("10장 중 \(index)번째").swipeLeft() }
        }
        XCTAssertEqual(Set(fileTexts).count, 10)

        // 가끔만 어긋나는 문제라, 고칠 때는 TEST_RUNNER_SWIPE_ROUNDS로 더 많이 되풀이해 본다.
        let rounds = Int(ProcessInfo.processInfo.environment["SWIPE_ROUNDS"] ?? "") ?? 8
        var mismatches: [String] = []
        for round in 0..<rounds {
            let isForward = !round.isMultiple(of: 2)
            for _ in 0..<5 {
                app.coordinate(withNormalizedOffset: CGVector(dx: isForward ? 0.9 : 0.2, dy: 0.17)).press(
                    forDuration: 0.01,
                    thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: isForward ? 0.2 : 0.9, dy: 0.17)),
                    withVelocity: 5_000, thenHoldForDuration: 0
                )
            }
            Thread.sleep(forTimeInterval: 2)
            let shown = settledIndex
            if fileText != fileTexts[shown] { mismatches.append("\(round)번째: \(shown + 1)번째 사진에 \(fileText)") }
        }
        XCTAssertEqual(mismatches, [])

        let star = app.buttons["즐겨찾기"]
        let label = page("10장 중 \(settledIndex + 1)번째").label
        star.tap()
        XCTAssertTrue(star.isSelected)
        Thread.sleep(forTimeInterval: 1)
        back(to: "받은 편지함")
        let saved = app.buttons["\(label), 즐겨찾기"]
        for _ in 0..<4 where !saved.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(saved.exists, label)
    }

    /// 태그로 거른 폴더에서 들어왔을 때, 거른 사진만 넘어가야 하고 접은 묶음은 대표 사진 한 장이어야 한다
    func testSwipeKeepsFilterAndStack() {
        app.launch()
        open("여행, 폴더 3 · 27장")
        open("2026.10 제주, 27장")
        open("콩이")
        open("엄마")
        XCTAssertTrue(app.staticTexts["콩이 + 엄마가 함께 나온 사진 · 3장 · 하위 폴더 포함"].waitForExistence(timeout: 5))
        photoButtons.firstMatch.tap()
        page("3장 중 1번째").swipeLeft()
        page("3장 중 2번째").swipeLeft()
        page("3장 중 3번째")
        back(to: "2026.10 제주")
        XCTAssertTrue(app.buttons["콩이"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["콩이"].isSelected)

        open("전체")
        open("2일차, 11장")
        open("필름 사진, 2026.10.03")
        // 2026.10.03의 사진은 모두 11장이고, 그중 5장이 묶음 하나로 접혀 있다.
        let stackIndex = 5
        for position in 1..<stackIndex { page("7장 중 \(position)번째").swipeLeft() }
        XCTAssertEqual(page("7장 중 \(stackIndex)번째").label, "사진, 2026.10.03 · 서귀포")
        XCTAssertTrue(app.staticTexts["IMG_4322.HEIC · 3.2MB"].exists)
    }

    /// 사진을 눌렀을 때, 정보 대신 사진이 화면을 채우고 넘겨도 그대로이며 다시 누르면 정보가 나와야 한다
    func testPhotoExpands() {
        app.launch()
        openDay1()
        XCTAssertTrue(photoButtons.firstMatch.waitForExistence(timeout: 5))
        photoButtons.firstMatch.tap()
        let height = page("12장 중 1번째").frame.height
        XCTAssertTrue(app.staticTexts["정보"].waitForExistence(timeout: 5))

        page("12장 중 1번째").tap()
        XCTAssertTrue(app.staticTexts["정보"].waitForNonExistence(timeout: 5))
        XCTAssertGreaterThan(page("12장 중 1번째").frame.height, height * 2)
        capture("whole-photo")
        page("12장 중 1번째").swipeLeft()
        let second = page("12장 중 2번째")
        XCTAssertGreaterThan(second.frame.height, height * 2)
        XCTAssertTrue(app.buttons["1일차 화면으로 돌아가기"].isHittable)
        XCTAssertTrue(app.buttons["즐겨찾기"].isHittable)
        second.tap()
        XCTAssertTrue(app.staticTexts["정보"].waitForExistence(timeout: 5))
        XCTAssertEqual(page("12장 중 2번째").frame.height, height, accuracy: 1)
    }

    /// 크게 본 채로 별을 켜고 껐을 때, 누른 대로 보이고 마지막 상태가 저장되어야 한다
    func testFavoriteInWholePhoto() {
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        let star = app.buttons["즐겨찾기"]
        XCTAssertTrue(star.waitForExistence(timeout: 5))
        page("10장 중 2번째").tap()
        XCTAssertTrue(app.staticTexts["정보"].waitForNonExistence(timeout: 5))

        for isOn in [true, false, true] {
            star.tap()
            // 저장이 끝나면 고른 값 대신 저장된 값을 보여준다.
            Thread.sleep(forTimeInterval: 1)
            XCTAssertEqual(star.isSelected, isOn)
        }
        capture("whole-photo-favorite")
        page("10장 중 2번째").swipeLeft()
        page("10장 중 3번째")
        XCTAssertFalse(star.isSelected)
        star.tap()
        Thread.sleep(forTimeInterval: 1)
        star.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(star.isSelected)
        back(to: "받은 편지함")
        XCTAssertTrue(app.buttons["사진, 2026.12.18 · 서울, 즐겨찾기"].waitForExistence(timeout: 5))
        open("폴더로 돌아가기")
        XCTAssertTrue(app.buttons["즐겨찾기, 8장"].waitForExistence(timeout: 5))
    }

    /// 정보를 읽기 전에 크게 봤을 때도, 읽기가 이어져 별과 사진의 이름이 나와야 한다
    func testWholePhotoBeforeInfoLoads() {
        app.launchEnvironment = ["MOCK_DELAY": "3"]
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        page("10장 중 2번째").tap()
        XCTAssertFalse(app.buttons["즐겨찾기"].exists)
        XCTAssertTrue(app.buttons["즐겨찾기"].waitForExistence(timeout: 6))
        XCTAssertGreaterThan(page("10장 중 2번째").frame.height, app.frame.height / 2)
        XCTAssertEqual(page("10장 중 2번째").label, "사진, 2026.12.18 · 서울")
    }

    /// 완전히 지우는 중인 사진을 바꾸려 했을 때, 이유를 알리고 다시 시도하라고 하지 않아야 한다
    func testPurgingPhotoCannotChange() {
        app.launchEnvironment = ["MOCK_PURGING_PHOTOS": "photo-01,photo-02"]
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        XCTAssertTrue(app.buttons["즐겨찾기"].waitForExistence(timeout: 5))
        app.buttons["즐겨찾기"].tap()
        let notice = app.staticTexts["완전히 지우는 중인 사진이라 즐겨찾기를 바꿀 수 없어요"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["즐겨찾기"].isSelected)
        XCTAssertFalse(app.buttons["다시 저장"].exists)
        capture("favorite-purging")
        open("닫기")
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5))

        open("날짜 바꾸기")
        XCTAssertTrue(app.buttons["이 날짜로 바꾸기"].waitForExistence(timeout: 5))
        dayButton(25).tap()
        app.buttons["이 날짜로 바꾸기"].tap()
        XCTAssertTrue(app.staticTexts["완전히 지우는 중인 사진이라 날짜를 바꿀 수 없어요"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["이 날짜로 바꾸기"].isEnabled)
        capture("date-purging")
        open("닫기")
        XCTAssertTrue(app.staticTexts["찍은 날, 2026.12.18"].waitForExistence(timeout: 5))
    }

    /// 보던 사진의 날짜를 바꿔 위쪽에 새 날짜가 생겼을 때, 돌아온 그리드에서 다른 사진은 제자리에 있어야 한다
    func testGridKeepsPlaceAfterDateChange() {
        app.launch()
        openInbox()
        let neighbor = app.buttons["동영상, 2026.12.16 · 여의도, 12분 34초"]
        XCTAssertTrue(app.buttons["전체"].waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.65)), withVelocity: .slow, thenHoldForDuration: 0.5)
        let place = neighbor.frame.minY
        capture("place-before")

        open("사진, 2026.12.18 · 서울")
        changeDay(to: 25)
        XCTAssertTrue(app.staticTexts["찍은 날, 2026.12.25"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["파일 날짜 2026.12.18"].exists)
        capture("date-changed")
        back(to: "받은 편지함")
        XCTAssertTrue(neighbor.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        capture("place-after")
        XCTAssertEqual(neighbor.frame.minY, place, accuracy: 1)
        app.swipeDown()
        app.swipeDown()
        XCTAssertTrue(app.staticTexts["2026.12.25 금, 서울"].waitForExistence(timeout: 5))
    }

    /// 즐겨찾기와 메모에서 들어왔을 때도, 그 화면의 순서대로 넘기고 왼쪽 끝에서 쓸어 돌아올 수 있어야 한다
    func testOpensFromCollections() {
        app.launch()
        open("즐겨찾기, 7장")
        XCTAssertTrue(photoButtons.firstMatch.waitForExistence(timeout: 5))
        let second = photoButtons.element(boundBy: 1).label
        photoButtons.firstMatch.tap()
        page("7장 중 1번째").swipeLeft()
        XCTAssertEqual(page("7장 중 2번째").label, spoken(second))
        // 즐겨찾기를 꺼도 보던 사진이 사라지지 않고, 돌아가면 목록에서 빠져 있다.
        XCTAssertTrue(app.buttons["즐겨찾기"].isSelected)
        app.buttons["즐겨찾기"].tap()
        XCTAssertFalse(app.buttons["즐겨찾기"].isSelected)
        page("7장 중 2번째")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(app.staticTexts["6장"].waitForExistence(timeout: 5))
        XCTAssertEqual(photoButtons.count, 6)
        open("폴더로 돌아가기")
        XCTAssertTrue(app.buttons["즐겨찾기, 6장"].waitForExistence(timeout: 5))

        open("메모, 3장")
        app.buttons.matching(NSPredicate(format: "label CONTAINS '애월 카페'")).firstMatch.tap()
        capture("from-memo")
        page("3장 중 2번째").swipeLeft()
        page("3장 중 3번째")
        XCTAssertTrue(app.staticTexts["딸기 케이크. 초가 자꾸 꺼져서 세 번 다시 켬."].exists)
        back(to: "메모")
        XCTAssertTrue(app.staticTexts["3장"].waitForExistence(timeout: 5))
    }

    /// 즐겨찾기를 저장하지 못했을 때, 고른 상태를 남기고 화면을 떠나도 알리며 다시 저장할 수 있어야 한다
    func testFailedFavoriteCanRetry() {
        app.launchEnvironment = ["MOCK_FAILED_EDITS": "1"]
        app.launch()
        openDay1()
        open("필름 사진, 2026.10.02")
        XCTAssertTrue(app.buttons["즐겨찾기"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["즐겨찾기"].isSelected)
        app.buttons["즐겨찾기"].tap()
        let notice = app.staticTexts["즐겨찾기 1장을 저장하지 못했어요"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["즐겨찾기"].isSelected)
        XCTAssertGreaterThanOrEqual(app.buttons["다시 저장"].frame.height.rounded(), 44)
        capture("favorite-failed")
        back(to: "1일차")
        XCTAssertTrue(app.buttons["전체"].waitForExistence(timeout: 5))
        XCTAssertTrue(notice.exists)
        // 같은 이름으로 읽히는 photo-42는 처음부터 즐겨찾기다.
        let favorites = app.buttons.matching(NSPredicate(format: "label == '필름 사진, 2026.10.02, 즐겨찾기'"))
        XCTAssertEqual(favorites.count, 1)

        app.buttons["다시 저장"].tap()
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
        XCTAssertTrue(favorites.element(boundBy: 1).waitForExistence(timeout: 5))
    }

    /// 저장이 느릴 때 별을 잇달아 눌러도, 마지막에 고른 상태로 남아야 한다
    func testRapidFavoriteTaps() {
        app.launchEnvironment = ["MOCK_DELAY": "1"]
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        let star = app.buttons["즐겨찾기"]
        XCTAssertTrue(star.waitForExistence(timeout: 8))
        for _ in 0..<5 { star.tap() }
        XCTAssertTrue(star.isSelected)
        Thread.sleep(forTimeInterval: 4)
        XCTAssertTrue(star.isSelected)
        back(to: "받은 편지함")
        XCTAssertTrue(app.buttons["사진, 2026.12.18 · 서울, 즐겨찾기"].waitForExistence(timeout: 5))
    }

    /// 날짜를 저장하지 못했을 때, 고른 날짜를 남기고 알리며 다시 저장하고 되돌릴 수 있어야 한다. 폰의 시간대가 달라도 찍은 곳의 날짜다
    func testDateRetryAndRevert() {
        app.launchEnvironment = ["MOCK_FAILED_EDITS": "1", "TZ": "Pacific/Honolulu"]
        app.launch()
        openInbox()
        open("스크린샷, 2026.12.15")
        XCTAssertTrue(app.staticTexts["찍은 날, 2026.12.15"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["파일 날짜 2026.12.15"].exists)
        open("날짜 바꾸기")
        XCTAssertTrue(app.buttons["이 날짜로 바꾸기"].waitForExistence(timeout: 5))
        XCTAssertFalse(revertButton.exists)
        dayButton(1).tap()
        app.buttons["이 날짜로 바꾸기"].tap()
        XCTAssertTrue(app.staticTexts["날짜를 바꾸지 못했어요. 다시 시도해 주세요"].waitForExistence(timeout: 5))
        XCTAssertTrue(dayButton(1).isSelected)
        capture("date-failed")
        app.buttons["이 날짜로 바꾸기"].tap()
        XCTAssertTrue(app.staticTexts["찍은 날, 2026.12.01"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["파일 날짜 2026.12.15"].exists)

        open("날짜 바꾸기")
        XCTAssertTrue(revertButton.waitForExistence(timeout: 5))
        capture("date-revert")
        revertButton.tap()
        XCTAssertTrue(app.staticTexts["찍은 날, 2026.12.15"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["파일 날짜 2026.12.15"].exists)
    }

    /// 날짜를 바꾼 뒤 다시 읽기가 계속 실패해도, 폴더 안의 머리글은 바꾼 날짜여야 한다
    func testGridFollowsEditWhenReloadFails() {
        // 폴더 홈, 폴더 안, 사진 정보를 읽은 다음부터 실패한다.
        app.launchEnvironment = ["MOCK_READS_BEFORE_FAILURE": "3", "MOCK_FAILED_READS": "9"]
        app.launch()
        openInbox()
        open("사진, 2026.12.18 · 서울")
        changeDay(to: 25)
        app.buttons["즐겨찾기"].tap()
        back(to: "받은 편지함")
        XCTAssertTrue(app.staticTexts["2026.12.25 금, 서울"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["사진, 2026.12.25 · 서울, 즐겨찾기"].exists)
        open("폴더로 돌아가기")
        XCTAssertTrue(app.buttons["즐겨찾기, 8장"].waitForExistence(timeout: 5))
    }

    /// 정보나 큰 사진을 읽지 못했을 때, 돌아갈 수 있고 다시 시도하면 나와야 한다
    func testLoadFailuresRecover() {
        app.launchEnvironment = [
            "MOCK_READS_BEFORE_FAILURE": "2", "MOCK_FAILED_READS": "1", "MOCK_FAILED_LARGE_THUMBNAILS": "3",
        ]
        app.launch()
        openInbox()
        open("동영상, 2026.12.16 · 여의도, 12분 34초")
        XCTAssertTrue(app.staticTexts["사진 정보를 불러오지 못했어요"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["사진 다시 불러오기"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["받은 편지함 화면으로 돌아가기"].isHittable)
        capture("info-failed")
        app.buttons["다시 시도"].tap()
        XCTAssertTrue(app.staticTexts["찍은 날, 2026.12.16"].waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label == '사진 다시 불러오기'")).allElementsBoundByIndex
            .first { abs($0.frame.midX - app.frame.midX) < 1 }?.tap()
        XCTAssertEqual(page("10장 중 4번째").label, "동영상, 2026.12.16 · 여의도, 12분 34초")
        capture("video")
        scrollTo(app.buttons["EXIF 원문"])
        app.buttons["EXIF 원문"].tap()
        XCTAssertEqual(app.buttons["EXIF 원문"].value as? String, "펼쳐짐")
        scrollTo(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'DateTimeOriginal'")).firstMatch)
        capture("exif")
    }

    /// 글자 크기를 가장 크게 했을 때도, 정보를 끝까지 읽고 날짜를 바꿀 수 있어야 한다
    func testLargestTextSize() {
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.buttons["검색"].waitForExistence(timeout: 5))
        let favorites = app.buttons["즐겨찾기, 7장"]
        for _ in 0..<6 where !favorites.isHittable { app.swipeUp() }
        favorites.tap()
        open(Self.film)
        XCTAssertTrue(app.staticTexts["정보"].waitForExistence(timeout: 5))
        capture("largest-photo-1")
        for label in ["날짜 바꾸기", "롤 7장 전부 바꾸기", "태그 추가", "링크 추가"] {
            for _ in 0..<12 where !infoScroll.frame.contains(app.buttons[label].frame) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.8))
                    .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.6)), withVelocity: .slow, thenHoldForDuration: 0.3)
            }
            XCTAssertTrue(infoScroll.frame.contains(app.buttons[label].frame), label)
            capture("largest-photo-\(label)")
        }
        scrollTo(app.staticTexts["EXIF 원문, 없음"])
        capture("largest-photo-bottom")
        for _ in 0..<12 where !app.buttons["날짜 바꾸기"].isHittable { infoScroll.swipeDown() }
        app.buttons["날짜 바꾸기"].tap()
        XCTAssertTrue(app.buttons["이 날짜로 바꾸기"].waitForExistence(timeout: 5))
        capture("largest-date-sheet")
        let close = app.buttons["닫기"].frame
        let title = app.staticTexts["날짜 바꾸기"].frame
        XCTAssertLessThan(title.height, close.height, "제목이 두 줄로 꺾였다")
        for _ in 0..<5 where !app.frame.contains(revertButton.frame) { app.swipeUp() }
        XCTAssertTrue(app.frame.contains(revertButton.frame))
        // 잘리지 않고 두 줄로 나오면 한 줄인 버튼보다 훨씬 높다.
        XCTAssertGreaterThan(revertButton.frame.height, app.buttons["이 날짜로 바꾸기"].frame.height * 1.5)
        capture("largest-date-sheet-bottom")
        revertButton.tap()
        XCTAssertTrue(app.staticTexts["찍은 날, 2026.11.20"].waitForExistence(timeout: 5))
    }

    private var infoScroll: XCUIElement { app.scrollViews["사진 정보"] }

    private var revertButton: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '파일 날짜로 되돌리기'")).firstMatch
    }

    private func dayButton(_ day: Int) -> XCUIElement {
        app.datePickers.firstMatch.buttons.matching(NSPredicate(format: "label CONTAINS ' \(day)일'")).firstMatch
    }

    /// 찍은 날을 고르는 시트에서 같은 달의 다른 날을 고르고 저장한다.
    private func changeDay(to day: Int) {
        open("날짜 바꾸기")
        XCTAssertTrue(app.buttons["이 날짜로 바꾸기"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["이 날짜로 바꾸기"].isEnabled)
        capture("date-sheet")
        dayButton(day).tap()
        app.buttons["이 날짜로 바꾸기"].tap()
        XCTAssertTrue(app.buttons["이 날짜로 바꾸기"].waitForNonExistence(timeout: 5))
    }

    /// 정보에 적힌 파일 이름과 용량.
    private var fileText: String {
        app.staticTexts.matching(NSPredicate(format: "label MATCHES '.+\\\\.(HEIC|MOV|PNG|jpg) · .+'")).firstMatch.label
    }

    /// 화면 한가운데에 보이는 사진이 열 장 중 몇 번째인지.
    private var settledIndex: Int {
        let pages = app.buttons.matching(NSPredicate(format: "value BEGINSWITH '10장 중 '")).allElementsBoundByIndex
        let shown = pages.first { abs($0.frame.minX) < 1 }?.value as? String ?? ""
        return (1...10).first { shown == "10장 중 \($0)번째" }.map { $0 - 1 } ?? 0
    }

    private static let film = "필름 사진, 2026.10.02 · 애월, 즐겨찾기"

    private var photoButtons: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label CONTAINS ', 2026.'"))
    }

    /// 화면에 멈춰 선 사진. XCUITest는 화면 밖에 미리 그려 둔 옆 장도 세므로 자리가 맞을 때까지 기다린다.
    @discardableResult
    private func page(_ position: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let page = app.buttons.matching(NSPredicate(format: "value == %@", position)).firstMatch
        let isSettled = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in MainActor.assumeIsolated { page.exists && abs(page.frame.minX) < 0.5 } },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [isSettled], timeout: 8), .completed, position, file: file, line: line)
        return page
    }

    /// 그리드의 칸에서는 즐겨찾기까지 읽고, 사진 정보에서는 별 버튼이 따로 읽는다.
    private func spoken(_ gridLabel: String) -> String { gridLabel.replacingOccurrences(of: ", 즐겨찾기", with: "") }

    private func openDay1() {
        open("여행, 폴더 3 · 27장")
        open("2026.10 제주, 27장")
        open("1일차, 12장")
    }

    private func openInbox() { open("받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요") }

    private func open(_ label: String) {
        let button = app.buttons[label].firstMatch
        // 작은 화면에서는 아래쪽 칸이 스크롤하기 전까지 만들어지지 않는다.
        if !button.waitForExistence(timeout: 5) {
            for _ in 0..<4 where !button.exists { app.swipeUp() }
        }
        XCTAssertTrue(button.exists, label)
        button.tap()
    }

    private func back(to origin: String) { open("\(origin) 화면으로 돌아가기") }

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<12 where !element.isHittable {
            infoScroll.swipeUp()
        }
        XCTAssertTrue(element.isHittable, element.debugDescription)
    }

    private func capture(_ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
