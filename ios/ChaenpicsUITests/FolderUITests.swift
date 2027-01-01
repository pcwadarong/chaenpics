import XCTest

final class FolderUITests: AppUITestCase {
    /// 탭을 오가고 인물, 즐겨찾기, 날짜별에서 사진을 열었을 때, 그 화면의 순서로 넘기고 왼쪽 끝에서 쓸어 돌아올 수 있어야 한다
    func testTabsAndCollections() {
        app.launch()
        // 처음 선택된 폴더도 다른 탭에서 돌아오며 눌러 본다.
        for label in ["정리", "인물", "설정", "폴더"] {
            open(label)
            assertText(label)
            XCTAssertEqual(["폴더", "정리", "인물", "설정"].filter { app.buttons[$0].isSelected }, [label])
        }
        capture("home")

        open("정리")
        XCTAssertTrue(app.buttons["큰 동영상, 1분 넘는 영상 1개, 1.2GB"].appears(within: 5))
        capture("cleanup")
        openCleanupKind("흐린 사진, 흔들림·초점 나감 4장, 11.7MB")
        assertText("흐린 사진 · 4장")
        capture("cleanup-blurry")
        openCleanupKind("비슷한 사진, 30분 안에 찍음 1묶음, 12.6MB")
        // 정리 칸은 용량까지 읽어서 앞부분으로 찾는다.
        let kept = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '사진, 2026.10.03 · 서귀포, 남길 사진'")).firstMatch
        XCTAssertTrue(kept.appears(within: 5))
        kept.tap()
        page("5장 중 1번째")
        swipeFromLeftEdge()
        XCTAssertTrue(app.buttons["비슷한 사진, 30분 안에 찍음 1묶음, 12.6MB"].appears(within: 5))
        capture("cleanup-similar")
        // 목데이터의 태그는 오늘 날짜로 세서, 날이 지나면 개수가 늘어난다.
        let temporaryTags = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '지울지 물을 임시 태그'")).firstMatch
        if !temporaryTags.appears(within: 5) { for _ in 0..<4 where !temporaryTags.exists { app.swipeUp() } }
        temporaryTags.tap()
        XCTAssertTrue(app.buttons["지우기, 파도, 2장"].appears(within: 5))
        capture("cleanup-temporary-tags")
        swipeFromLeftEdge()
        XCTAssertTrue(temporaryTags.appears(within: 5))

        open("인물")
        capture("people")
        open("지민, 2장")
        XCTAssertTrue(app.buttons["모임, 함께 1장"].appears(within: 5))
        capture("connections")
        photoButtons.firstMatch.tap()
        page("2장 중 1번째").swipeLeft()
        page("2장 중 2번째")
        open("정보 보기")
        open("모임")
        XCTAssertTrue(app.buttons["지민, 함께 1장"].appears(within: 5))
        back(to: "사진")
        back(to: "지민")
        // 길게 눌렀다 떼면 좁혀지지 않고 가운데로 온다.
        let gathering = app.buttons["모임, 함께 1장"]
        XCTAssertTrue(gathering.appears(within: 5))
        gathering.press(forDuration: 1)
        XCTAssertTrue(app.buttons["지민, 함께 1장"].appears(within: 5))
        XCTAssertFalse(app.buttons["지민, 함께 1장"].isSelected)
        XCTAssertEqual(photoButtons.count, 1)
        capture("connections-moved")
        swipeFromLeftEdge()
        XCTAssertTrue(app.buttons["콩이, 14장"].appears(within: 5))
        open("폴더")

        open("즐겨찾기, 7장")
        XCTAssertTrue(photoButtons.firstMatch.appears(within: 5))
        let photos = photoButtons.allElementsBoundByIndex
        XCTAssertEqual(photos.count, 7)
        // 사진이 칸 밖으로 넘치면 VoiceOver 영역이 옆 칸과 겹친다.
        let frames = photos.map(\.frame)
        for (index, frame) in frames.enumerated() {
            XCTAssertFalse(frames[(index + 1)...].contains { $0.intersects(frame) })
        }
        let second = photos[1].label.replacingOccurrences(of: ", 즐겨찾기", with: "")
        photos[0].tap()
        page("7장 중 1번째").swipeLeft()
        XCTAssertEqual(page("7장 중 2번째").label, second)
        // 즐겨찾기를 꺼도 보던 사진이 사라지지 않고, 돌아가면 목록에서 빠져 있다.
        app.buttons["즐겨찾기 해제"].tap()
        XCTAssertTrue(app.buttons["즐겨찾기"].appears(within: 5))
        page("7장 중 2번째")
        swipeFromLeftEdge()
        assertText("6장")
        XCTAssertEqual(photoButtons.count, 6)
        swipeFromLeftEdge()
        XCTAssertTrue(app.buttons["즐겨찾기, 6장"].appears(within: 5))

        // 홈에서 한 번 더 쓸어도 화면이 멈추지 않아야 한다.
        swipeFromLeftEdge()
        open("날짜별")
        open("이전 달")
        open("이전 달")
        open("2026.10.02 금, 사진 12장, 메모 있음")
        scrollTo(app.buttons["제주 첫날. 바람이 많이 불었지만 바다는 맑았다."])
        capture("days-calendar")
        open("사진 7장 더 보기")
        photoButtons.element(boundBy: 11).tap()
        page("12장 중 12번째")
        back(to: "날짜별")
        XCTAssertTrue(app.buttons["2026.10.02 금, 사진 12장, 메모 있음"].isSelected)

        open("2026.10.05 월, 사진 없음")
        scrollTo(app.buttons["메모 추가"])
        app.buttons["메모 추가"].tap()
        let memo = app.textFields["메모"]
        XCTAssertTrue(memo.appears(within: 5))
        memo.typeText("쉬는 날")
        assertText("2026.10.05 월")
        capture("day-memo-sheet")
        // 쓰던 글이 있는 시트는 위젯을 눌러도 닫지 않고 마치고 다시 누르라고만 알린다.
        openWidgetLink("chaenpics://photo/photo-01")
        // 알림은 시트와 키보드에 가리지 않고 눌러 닫을 수 있어야 한다.
        let busy = app.staticTexts["쓰던 것을 마치고 다시 눌러 주세요"]
        XCTAssertTrue(waitUntil(timeout: 5) { busy.exists && busy.isHittable })
        capture("widget-link-busy")
        // 메모 칸은 빈 칸일 때만 "메모"로 찾혀서 쓴 글로 찾는다.
        XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value == '쉬는 날'")).firstMatch.exists)
        open("저장")
        XCTAssertTrue(app.buttons["2026.10.05 월, 사진 없음, 메모 있음"].appears(within: 5))
        XCTAssertTrue(app.buttons["쉬는 날"].appears(within: 5))
        capture("day-memo")

        // 위젯을 누르면 다른 탭에 떠 있는 시트를 닫고 폴더 탭에서 그 사진을 연다. 돌아가면 폴더 홈이다.
        open("인물")
        open("반려동물 추가")
        let petName = app.textFields.firstMatch
        XCTAssertTrue(petName.appears(within: 5))
        openWidgetLink("chaenpics://photo/photo-01")
        page("1장 중 1번째")
        XCTAssertFalse(petName.exists)
        // 사진 화면은 탭 막대를 숨긴다. 폴더 탭에서 열렸는지는 뒤로 버튼의 이름("폴더")으로 본다.
        XCTAssertFalse(app.buttons["인물"].exists)
        capture("widget-link")
        back(to: "폴더")
        XCTAssertTrue(app.buttons["받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요"].appears(within: 5))
        // UIKit으로 닫은 시트도 SwiftUI가 닫힌 것으로 알아 다시 열 수 있어야 한다.
        open("인물")
        open("반려동물 추가")
        XCTAssertTrue(petName.appears(within: 5))
    }

    /// 위젯을 누르면 고른 곳의 목록 안에서 사진을 열고, 넘기면 그 목록의 사진이, 닫으면 그 목록이 나와야 한다.
    func testWidgetOpensInPlace() {
        app.launch()
        XCTAssertTrue(app.buttons["받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요"].appears(within: 10))

        // 여행 위젯의 사진이 2일차의 접힌 비슷한 사진 묶음 안에 있다. 묶음을 펼친 2일차의 11장 안에서 연다.
        openWidgetLink("chaenpics://photo/photo-47?from=folder:folder-travel")
        let first = pageStarting("11장 중 ")
        let opened = first.value as? String ?? ""
        capture("widget-in-place-folder")
        first.swipeLeft()
        XCTAssertTrue(waitUntil(timeout: 8) { (pageStarting("11장 중 ").value as? String) != opened }, "옆 사진으로 넘어가야 한다")
        capture("widget-in-place-folder-swiped")
        back(to: "2일차")
        // 묶음을 펼친 채로 돌아온다.
        XCTAssertTrue(app.buttons["묶음 접기"].firstMatch.appears(within: 5))
        capture("widget-in-place-folder-back")
        // 위 폴더를 거쳐 폴더 홈으로 돌아간다.
        back(to: "2026.10 제주")
        back(to: "여행")
        back(to: "폴더")
        XCTAssertTrue(app.buttons["받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요"].appears(within: 5))

        // 즐겨찾기 위젯은 즐겨찾기 7장 안에서 연다.
        openWidgetLink("chaenpics://photo/photo-30?from=favorites")
        let favorite = pageStarting("7장 중 ")
        let favoriteOpened = favorite.value as? String ?? ""
        favorite.swipeLeft()
        XCTAssertTrue(waitUntil(timeout: 8) { (pageStarting("7장 중 ").value as? String) != favoriteOpened })
        back(to: "즐겨찾기")
        back(to: "폴더")

        // 인물 위젯은 그 사람의 사진 안에서 연다.
        openWidgetLink("chaenpics://photo/photo-28?from=tag:tag-mom")
        pageStarting("7장 중 ")
        capture("widget-in-place-person")
        back(to: "엄마")
        // 같은 화면에서 콩이를 가운데로 옮긴 뒤 엄마 위젯을 또 누르면 콩이가 아니라 엄마의 목록에서 열어야 한다.
        let kongi = app.buttons["콩이, 함께 3장"]
        XCTAssertTrue(kongi.appears(within: 5))
        kongi.press(forDuration: 1)
        XCTAssertTrue(app.buttons["엄마, 함께 3장"].appears(within: 5))
        openWidgetLink("chaenpics://photo/photo-28?from=tag:tag-mom")
        pageStarting("7장 중 ")
        back(to: "엄마")
        // 이웃으로 좁혀 두어도 엄마의 전체 사진 안에서 연다.
        let kongiAgain = app.buttons["콩이, 함께 3장"]
        XCTAssertTrue(kongiAgain.appears(within: 5))
        kongiAgain.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { self.photoButtons.count == 3 })
        openWidgetLink("chaenpics://photo/photo-28?from=tag:tag-mom")
        pageStarting("7장 중 ")
        back(to: "엄마")
        back(to: "폴더")

        // 고르는 중이면 고른 것을 버리지 않고 알리기만 한다.
        open("받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요")
        open("선택")
        photoButtons.element(boundBy: 0).tap()
        openWidgetLink("chaenpics://photo/photo-30?from=favorites")
        XCTAssertTrue(app.staticTexts["고르기를 마치고 다시 눌러 주세요"].appears(within: 5))
        XCTAssertFalse(app.otherElements["사진 화면"].exists)
        capture("widget-in-place-selecting")
    }

    /// 다른 폴더가 열린 채 위젯을 누르면 같은 깊이의 그 폴더 화면이 새 폴더로 바뀌어, 새 폴더의 목록 안에서 사진을 열어야 한다.
    func testWidgetOpensOverOtherFolder() {
        app.launch()
        open("받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요")
        openWidgetLink("chaenpics://photo/photo-11?from=folder:folder-archive")
        pageStarting("8장 중 ")
        back(to: "아카이브")
        back(to: "폴더")

        // 2일차 사진을 연 채로 1일차 사진을 누른다.
        openWidgetLink("chaenpics://photo/photo-47?from=folder:folder-travel")
        pageStarting("11장 중 ")
        openWidgetLink("chaenpics://photo/photo-32?from=folder:folder-travel")
        pageStarting("12장 중 ")
        capture("widget-over-other-folder")
        back(to: "1일차")
        // 사진을 닫고 1일차 목록만 둔 채 2일차 사진을 누른다.
        openWidgetLink("chaenpics://photo/photo-47?from=folder:folder-travel")
        pageStarting("11장 중 ")
        back(to: "2일차")
        back(to: "2026.10 제주")
    }

    /// 다른 탭을 보던 중 위젯을 눌러도 열리고, 닫은 뒤 탭을 오가도 그 사진이 다시 열리지 않아야 한다.
    func testWidgetFromOtherTabs() {
        app.launch()
        XCTAssertTrue(app.buttons["받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요"].appears(within: 10))
        for tab in ["날짜별", "설정"] {
            tapTab(tab)
            openWidgetLink("chaenpics://photo/photo-30?from=favorites")
            pageStarting("7장 중 ")
            back(to: "즐겨찾기")
            // 폴더 탭은 다시 나타날 때 같은 요청을 또 보지만 다시 열지 않는다.
            tapTab("날짜별")
            tapTab("폴더")
            XCTAssertTrue(app.navigationBars.buttons["폴더"].appears(within: 5), "즐겨찾기 목록에 남아 있다")
            XCTAssertFalse(app.otherElements["사진 화면"].appears(within: 2), "\(tab): 닫은 사진이 다시 열렸다")
            back(to: "폴더")
        }
    }

    /// 선택 바의 "날짜별"로 탭을 옮겨도 고른 것이 남아 위젯을 막고, 고른 것을 빼거나 그 화면을 닫으면 다시 열려야 한다.
    func testWidgetKeepsPicksAcrossTabs() {
        app.launch()
        let inbox = "받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요"
        open(inbox)
        open("선택")
        photoButtons.element(boundBy: 0).tap()
        open("날짜별에서 보기")
        openWidgetLink("chaenpics://photo/photo-30?from=favorites")
        XCTAssertTrue(app.staticTexts["고르기를 마치고 다시 눌러 주세요"].appears(within: 5))
        XCTAssertFalse(app.otherElements["사진 화면"].exists)
        capture("widget-picks-other-tab")

        // 폴더 탭으로 돌아오면 고른 그대로다. 고른 것을 빼면 막지 않는다.
        tapTab("폴더")
        XCTAssertTrue(app.buttons["고른 사진 이동"].appears(within: 5))
        photoButtons.element(boundBy: 0).tap()
        openWidgetLink("chaenpics://photo/photo-30?from=favorites")
        pageStarting("7장 중 ")
        back(to: "즐겨찾기")
        back(to: "폴더")

        // 고른 채로 그 화면을 닫으면 풀린다.
        open(inbox)
        open("선택")
        photoButtons.element(boundBy: 0).tap()
        back(to: "폴더")
        openWidgetLink("chaenpics://photo/photo-30?from=favorites")
        pageStarting("7장 중 ")
    }

    /// 하단 탭의 버튼. 폴더 탭의 뒤로 버튼도 이름이 "폴더"라 화면 아래쪽에 있는 것을 고른다.
    /// 사진 화면을 닫는 동안에는 탭 막대가 숨어 있어 나올 때까지 기다린다.
    private func tapTab(_ label: String) {
        var tab: XCUIElement?
        _ = waitUntil(timeout: 5) {
            tab = app.buttons.matching(NSPredicate(format: "label == %@", label))
                .allElementsBoundByIndex.last { $0.exists && $0.isHittable && $0.frame.minY > app.frame.midY }
            return tab != nil
        }
        XCTAssertNotNil(tab, label)
        tab?.tap()
    }

    /// 위젯으로 연 목록은 사진 화면에서 돌아올 때만 마지막 사진의 칸으로 가고, 검색에 갔다 돌아올 때는 보던 자리에 있어야 한다.
    func testWidgetReturnScrollsOnce() {
        app.launchEnvironment["MOCK_EXTRA_PHOTOS"] = "300"
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '받은 편지함'")).firstMatch.appears(within: 10))
        openWidgetLink("chaenpics://photo/photo-many-150?from=folder:folder-inbox")
        pageStarting("310장 중 ")
        back(to: "받은 편지함")
        let widgetDay = app.buttons.matching(NSPredicate(format: "label CONTAINS '2026.12.12'"))
        XCTAssertTrue(waitUntil(timeout: 5) { widgetDay.allElementsBoundByIndex.contains(where: \.isHittable) }, "돌아오면 그 칸이 보인다")
        // 그 날에서 멀어진 뒤 검색에 갔다 온다.
        for _ in 0..<4 { app.swipeUp() }
        XCTAssertFalse(widgetDay.allElementsBoundByIndex.contains(where: \.isHittable))
        let seen = photoButtons.allElementsBoundByIndex.first(where: \.isHittable)?.label
        open("검색")
        XCTAssertTrue(app.searchFields.firstMatch.appears(within: 5))
        swipeFromLeftEdge()
        XCTAssertTrue(app.searchFields.firstMatch.disappears(within: 5))
        sleep(1)
        XCTAssertFalse(widgetDay.allElementsBoundByIndex.contains(where: \.isHittable), "위젯 사진의 칸으로 또 스크롤하지 않는다")
        XCTAssertEqual(photoButtons.allElementsBoundByIndex.first(where: \.isHittable)?.label, seen)
        capture("widget-return-after-search")
    }

    /// 값이 `prefix`로 시작하는 사진 화면의 쪽. 순서를 정하지 않고 몇 장 안에서 열렸는지만 볼 때 쓴다.
    @discardableResult
    private func pageStarting(_ prefix: String) -> XCUIElement {
        let page = app.buttons.matching(NSPredicate(format: "value BEGINSWITH %@", prefix)).firstMatch
        XCTAssertTrue(waitUntil(timeout: 8) { page.exists && abs(page.frame.minX) < 0.5 }, prefix)
        return page
    }

    /// 새 폴더와 하위 폴더를 만들었을 때, 바로 보이고 들어갈 수 있으며 고른 순서대로 놓여야 한다
    func testCreateFolders() {
        app.launch()
        createFolder("빈 폴더", from: "새 폴더")
        assertText("폴더 8 · 사진 60장 · 1.6GB")
        let created = app.buttons["빈 폴더, 0장"]
        let keep = app.buttons["간직, 6장"]
        XCTAssertLessThan(created.frame.minY, keep.frame.minY, "최근에 만든 폴더가 맨 앞이다")
        open("폴더 정렬")
        open("이름순")
        XCTAssertTrue(waitUntil(timeout: 5) {
            (keep.frame.minY, keep.frame.minX) < (created.frame.minY, created.frame.minX)
        })

        // 폴더 카드를 꾹 누르면 메뉴에서 하위 폴더를 만든다. 홈 카드의 폴더 수가 바로 는다.
        keep.press(forDuration: 1)
        capture("folder-card-menu")
        createFolder("콩이", from: "하위 폴더 만들기")
        XCTAssertTrue(app.buttons["간직, 폴더 1 · 6장"].appears(within: 5))

        created.tap()
        assertText("아직 사진이 없어요")
        // 하위 폴더가 없는 폴더에서도 꾹 누르지 않고 더 보기로 만든다.
        open("더 보기")
        createFolder("인물", from: "하위 폴더 만들기")
        open("인물, 0장")
        XCTAssertTrue(app.navigationBars.buttons["빈 폴더"].appears(within: 5))
        capture("empty-folder")
    }

    /// 폴더 카드를 꾹 눌러 이름을 바꿀 때, 시트가 지금 이름을 채운 채 열리고 같은 위치의 이름은 시트에서 막아야 한다.
    /// 서버가 거절하면 원래 이름으로 돌아가며 알림창으로 알리고, 다시 바꾸면 카드와 폴더 안 제목이 새 이름이어야 한다.
    /// 받은 편지함에는 이름 바꾸기가 없어야 한다
    func testRenameFolder() {
        // 첫 쓰기 한 번만 서버에 닿지 못한다.
        app.launchEnvironment["MOCK_FAILED_EDITS"] = "1"
        app.launch()
        // 받은 편지함은 하위 폴더도 이름 바꾸기도 없어 "더 보기"가 없다.
        openInbox()
        XCTAssertTrue(photoButtons.firstMatch.appears(within: 5))
        XCTAssertFalse(app.buttons["더 보기"].exists)
        back(to: "폴더")

        // 앱이 이름으로 찾는 맨 위 폴더는 바꾸면 멈추는 것을 시트에 한 줄로 알린다.
        let blog = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '블로그 대기'")).firstMatch
        XCTAssertTrue(blog.appears(within: 5))
        blog.press(forDuration: 1)
        // 메뉴가 다 열리기 전에 누르면 닿지 않는다. 화면을 찍는 동안 기다린다(아래 간직도 같다).
        capture("rename-note-menu")
        open("이름 바꾸기")
        assertText("이름을 바꾸면 정리 탭과 알림이 이 폴더를 찾지 못해요")
        capture("rename-note")
        app.buttons["닫기"].tap()
        XCTAssertTrue(app.textFields["폴더 이름"].disappears(within: 5))

        let keep = app.buttons["간직, 6장"]
        XCTAssertTrue(keep.appears(within: 5))
        keep.press(forDuration: 1)
        capture("rename-menu")
        open("이름 바꾸기")
        let field = app.textFields["폴더 이름"]
        XCTAssertTrue(field.appears(within: 5))
        XCTAssertEqual(field.value as? String, "간직")
        capture("rename-sheet")

        func retype(_ name: String) {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (field.value as? String)?.count ?? 0))
            field.typeText(name)
            app.buttons["바꾸기"].tap()
        }
        retype("아카이브")
        assertText("이미 있는 폴더예요")
        capture("rename-taken")

        retype("오래 간직")
        XCTAssertTrue(field.disappears(within: 5))
        XCTAssertTrue(app.alerts["이름을 바꾸지 못했어요"].appears(within: 5))
        XCTAssertTrue(app.alerts.staticTexts["다시 시도해 주세요"].exists)
        capture("rename-failed")
        app.alerts.buttons["확인"].tap()
        XCTAssertTrue(keep.appears(within: 5))

        keep.press(forDuration: 1)
        open("이름 바꾸기")
        XCTAssertTrue(field.appears(within: 5))
        retype("오래 간직")
        let renamed = app.buttons["오래 간직, 6장"]
        XCTAssertTrue(renamed.appears(within: 5))
        capture("renamed-home")

        renamed.tap()
        XCTAssertTrue(app.descendants(matching: .any)["오래 간직, 6장"].firstMatch.appears(within: 5))
        open("더 보기")
        XCTAssertTrue(app.buttons["이름 바꾸기"].appears(within: 5))
        capture("rename-in-folder-menu")
    }

    /// 폴더 안에서 거르고, 묶음을 펼치고, 사진을 보고 왔을 때, 위쪽이 밀리지 않고 고른 상태 그대로여야 하며 뒤로 버튼으로 돌아올 수 있어야 한다.
    /// 검색에서 사진을 보고 왔을 때도 쓰던 검색어와 결과가 그대로여야 한다
    func testFilterStackAndPath() {
        app.launch()
        open("여행, 폴더 3 · 27장")
        // 바로 든 사진이 없어도 하위 폴더 카드와 장 수로 보이니 따로 알리지 않는다.
        XCTAssertTrue(app.descendants(matching: .any)["여행, 27장"].firstMatch.appears(within: 5))
        XCTAssertFalse(app.staticTexts["사진 27장은 모두 하위 폴더에 있어요"].exists)
        open("2026.10 제주, 10.01–10.04, 27장")
        // 제목 옆 장 수는 하위 폴더까지 센 수이고, 바로 든 사진의 수를 따로 적지 않는다.
        XCTAssertTrue(app.descendants(matching: .any)["2026.10 제주, 27장"].firstMatch.appears(within: 5))
        XCTAssertFalse(app.staticTexts["이 폴더에 바로 든 사진 · 4장"].exists)
        // 막대는 늘 제자리라 그 아래 첫 줄인 하위 폴더 칸으로 본다.
        let home = app.buttons["1일차, 12장"]
        let top = home.frame.minY

        for label in ["콩이", "엄마"] {
            open(label)
            XCTAssertEqual(home.frame.minY, top, accuracy: 0.5, label)
        }
        XCTAssertEqual(photoButtons.count, 3)
        capture("filter-people")
        photoButtons.firstMatch.tap()
        page("3장 중 1번째").swipeLeft()
        page("3장 중 2번째")
        back(to: "2026.10 제주")
        XCTAssertTrue(app.buttons["콩이"].appears(within: 5))
        XCTAssertTrue(app.buttons["콩이"].isSelected)
        XCTAssertFalse(app.buttons["전체"].isSelected)
        for label in ["전체", "바다"] {
            open(label)
            XCTAssertEqual(home.frame.minY, top, accuracy: 0.5, label)
        }
        XCTAssertFalse(app.buttons["콩이"].isSelected)
        open("묶음 5장, 사진, 2026.10.03 · 서귀포, 즐겨찾기")
        XCTAssertTrue(app.buttons["묶음 접기"].appears(within: 5))
        XCTAssertEqual(home.frame.minY, top, accuracy: 0.5)

        open("전체")
        open("2일차, 11장")
        let stack = app.buttons["묶음 5장, 사진, 2026.10.03 · 서귀포, 즐겨찾기"]
        XCTAssertTrue(stack.appears(within: 5))
        XCTAssertEqual(photoButtons.count, 7)
        stack.tap()
        XCTAssertTrue(app.buttons["묶음 접기"].appears(within: 5))
        XCTAssertEqual(photoButtons.count, 11)
        capture("stack-expanded")
        app.buttons["필름 사진, 2026.10.03"].firstMatch.tap()
        page("11장 중 1번째")
        back(to: "2일차")
        open("묶음 접기")
        XCTAssertTrue(stack.appears(within: 5))

        // 깊이 들어간 폴더에서는 뒤로 버튼을 길게 눌러 더 앞의 폴더로 바로 간다.
        app.navigationBars.buttons["2026.10 제주"].press(forDuration: 1)
        open("여행")
        XCTAssertTrue(app.descendants(matching: .any)["여행, 27장"].firstMatch.appears(within: 5))
        open("2026.10 제주, 10.01–10.04, 27장")
        back(to: "여행")
        back(to: "폴더")
        XCTAssertTrue(app.buttons["새 폴더"].appears(within: 5))

        open("검색")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.appears(within: 5))
        // 누르지 않고 바로 쓴다. 검색을 열면 검색 막대에 커서가 있어야 한다.
        field.typeText("애월 콩이")
        assertText("사진 4장")
        XCTAssertTrue(["장소 · 애월", "반려동물 · 콩이"].allSatisfy { app.buttons[$0].isSelected })
        capture("search")
        // 메모 카드에도 날짜가 있어 칸만 고른다. 첫 칸은 필름 사진이라 둘째 칸(라이브 포토)이 열린다.
        let found = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '사진, 2026.' OR label BEGINSWITH '라이브 포토, 2026.'"))
        scrollTo(found.firstMatch)
        found.firstMatch.tap()
        page("4장 중 2번째")
        back(to: "검색")
        assertText("사진 4장")
        XCTAssertTrue(app.keyboards.firstMatch.disappears(within: 5), "돌아왔을 때 키보드가 결과를 가린다")
        capture("search-returned")
        // 지도의 핀과 아래 그리드가 같은 4장을 센다. 필름 사진은 바꾼 위치로 같은 핀에 든다.
        open("지도")
        XCTAssertTrue(app.buttons["애월읍 · 제주, 사진 4장"].appears(within: 10))
        assertText("사진 지도 범위 4장")
        XCTAssertTrue(app.buttons["지도"].isSelected)
        capture("search-map")
        open("사진")
        open("선택")
        found.firstMatch.tap()
        XCTAssertTrue(found.firstMatch.isSelected)
        open("선택 취소")
        // iOS 검색 막대는 켜져 있는 동안 뒤로 버튼을 숨긴다. 검색을 끄고 나서 뒤로 간다.
        let cancel = app.navigationBars.buttons.matching(NSPredicate(format: "label IN {'취소', 'Cancel', '닫기', 'Close'}")).firstMatch
        XCTAssertTrue(cancel.appears(within: 5))
        cancel.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["새 폴더"].appears(within: 5))
    }

    /// 사진이 없는 빈칸을 쓸어도 스크롤되고, 칸을 꾹 눌러 고르기를 시작하고, 돌아온 첫 줄을 끌어 고르거나 뺄 수 있어야 한다.
    /// 묶음을 누르고 다른 칸을 드래그로 이어 골라 내보내거나, 삭제하거나, 새 폴더로 옮기거나, 날짜를 바꿨을 때, 고른 사진만 바뀌고 한 번에 되돌릴 수 있어야 한다.
    /// 다시 버린 사진은 휴지통에서 복구할 수 있어야 한다
    func testSelectTrashAndUndo() {
        // 비우기 한 번만 서버에 닿지 못한다.
        app.launchEnvironment["MOCK_FAILED_PURGES"] = "1"
        app.launch()
        openInbox()
        XCTAssertTrue(photoButtons.firstMatch.appears(within: 5))
        let firstRow = ["사진, 2026.12.18", "사진, 2026.12.18 · 서울"].map { app.buttons[$0] }
        let top = firstRow[0].frame.minY
        // 둘째 줄부터는 한 줄에 사진이 한 장이라 오른쪽이 비어 있다.
        func swipeBlank(from start: CGFloat, to end: CGFloat) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: start))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: end)))
        }
        swipeBlank(from: 0.75, to: 0.35)
        XCTAssertTrue(waitUntil(timeout: 5) { !firstRow[0].exists || firstRow[0].frame.minY < top - 100 }, "빈칸을 쓸어도 스크롤되지 않는다")
        app.swipeDown()
        // 두 손가락으로 벌리면 한 줄에 한 장, 오므리면 열 장이 되고 다시 세 장으로 돌아온다.
        // 손가락 밑의 사진이 화면에 남고, 칸이 눌리거나 골라지지 않는다.
        // 벌릴 때는 그리드가 든 스크롤 영역을 잡는다. 작은 칸을 잡으면 칸 크기만큼밖에 벌리지 못한다.
        // 오므릴 때는 가운데 칸을 잡는다. 화면 높이의 영역을 잡고 오므리면 손가락 하나가 위아래 막대에서 시작해 스크롤만 된다.
        let threeWidth = firstRow[0].frame.width
        // 칩 줄도 가로 스크롤 영역이라 가장 높은 것을 고른다.
        let grid = app.scrollViews.allElementsBoundByIndex.max { $0.frame.height < $1.frame.height } ?? app.scrollViews.firstMatch
        let center = CGPoint(x: app.frame.midX, y: app.frame.midY)
        // 가볍게 벌리고 오므려도 한 단계 바뀐다. 인식기는 손가락이 움직인 뒤에 시작해 그만큼을 배율에 넣지 않는다.
        // 1.15배는 인식기에 1.016배로만 들어와(로그로 잰 값) 예전에는 바뀌지 않았고, 이제는 두 번째 손가락이 닿은 때부터 재서 바뀐다.
        func centerPhoto() -> XCUIElement? {
            photoButtons.allElementsBoundByIndex.filter(\.isHittable).min {
                hypot($0.frame.midX - center.x, $0.frame.midY - center.y) < hypot($1.frame.midX - center.x, $1.frame.midY - center.y)
            }
        }
        // 위아래 막대에 걸친 칸을 오므리면 손가락 하나가 막대에 닿아 오므리기로 받지 않는다.
        // 한 줄에 한 장이면 막대 사이에 다 들어온 칸이 없을 수 있어(아래 탭 막대 높이에 따라 다르다), 가운데 칸을 천천히 끌어 막대 사이로 옮긴 뒤 잡는다.
        let barsTop = app.navigationBars.firstMatch.frame.maxY
        let barsBottom = app.buttons["설정"].frame.minY
        func photoBetweenBars() -> XCUIElement? {
            guard let photo = centerPhoto() else { return nil }
            let frame = photo.frame
            let shift = frame.minY < barsTop ? barsTop - frame.minY + 40 : frame.maxY > barsBottom ? barsBottom - frame.maxY - 40 : 0
            if shift != 0 {
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: shift)), withVelocity: .slow, thenHoldForDuration: 0.3)
            }
            return photo
        }
        func shownWidth() -> CGFloat { centerPhoto()?.frame.width ?? 0 }
        grid.pinch(withScale: 1.15, velocity: 1)
        XCTAssertTrue(waitUntil(timeout: 3) { shownWidth() > threeWidth * 2.5 }, "가볍게 벌려도 한 줄에 한 장이 되지 않는다")
        photoBetweenBars()?.pinch(withScale: 0.85, velocity: -1)
        XCTAssertTrue(waitUntil(timeout: 3) { abs(shownWidth() - threeWidth) < 1 }, "가볍게 오므려도 한 줄에 세 장으로 돌아오지 않는다")
        // 스크롤한 바로 뒤에 벌려도 바뀐다. XCUITest는 앱이 멈출 때까지 기다려서 미끄러지는 도중에 벌리지는 못한다.
        grid.swipeUp(velocity: .fast)
        grid.pinch(withScale: 1.25, velocity: 1)
        XCTAssertTrue(waitUntil(timeout: 3) { shownWidth() > threeWidth * 2.5 }, "스크롤 중에 벌리면 바뀌지 않는다")
        XCTAssertFalse(app.buttons["선택 취소"].exists, "벌리다 고르기가 시작됐다")
        XCTAssertTrue(app.buttons["선택"].exists, "벌리다 사진이 열렸다")
        photoBetweenBars()?.pinch(withScale: 0.8, velocity: -1)
        XCTAssertTrue(waitUntil(timeout: 3) { abs(shownWidth() - threeWidth) < 1 })
        for _ in 0..<3 { app.swipeDown() }
        // XCUITest의 두 손가락은 7.8pt 사이에서 시작해, 앱이 닿은 때부터 재면 3배가 5.4배, 2.5배가 4.5배쯤이다(로그로 잰 값).
        // 3 → 1 → 3 → 10 → 3을 지난다.
        for scale in [3.0, 0.33, 0.3, 2.5] as [CGFloat] {
            let fingered = photoButtons.allElementsBoundByIndex.filter(\.isHittable).min {
                hypot($0.frame.midX - center.x, $0.frame.midY - center.y) < hypot($1.frame.midX - center.x, $1.frame.midY - center.y)
            }?.label ?? ""
            let photo = app.buttons[fingered].firstMatch
            (scale > 1 ? grid : photo).pinch(withScale: scale, velocity: scale > 1 ? 1 : -1)
            XCTAssertTrue(waitUntil(timeout: 3) { photo.isHittable }, "\(scale)배 뒤 손가락 밑의 사진(\(fingered))이 사라졌다")
            XCTAssertFalse(app.buttons["선택 취소"].exists, "벌리다 고르기가 시작됐다")
            XCTAssertTrue(app.buttons["선택"].exists, "벌리다 사진이 열렸다")
            if scale == 3.0 { XCTAssertGreaterThan(firstRow[0].frame.width, threeWidth * 2.5); capture("grid-zoom-1") }
            if scale == 0.3 { XCTAssertLessThan(firstRow[0].frame.width, threeWidth / 2.5); capture("grid-zoom-10") }
        }
        for _ in 0..<3 { app.swipeDown() }
        XCTAssertEqual(firstRow[0].frame.width, threeWidth, accuracy: 1)
        // 칸에서 시작해도 손가락이 움직이면 스크롤이라 고르기가 시작되지 않는다. 가만히 꾹 누르면 그 칸을 고른 채 시작한다.
        firstRow[0].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8)),
            withVelocity: .slow, thenHoldForDuration: 1
        )
        XCTAssertTrue(app.buttons["선택"].appears(within: 2), "움직인 손가락이 꾹 누르기로 잡혔다")
        XCTAssertFalse(app.buttons["선택 취소"].exists)
        firstRow[0].press(forDuration: 1)
        XCTAssertTrue(app.buttons["선택 취소"].appears(within: 5))
        XCTAssertEqual(firstRow.map(\.isSelected), [true, false])
        capture("long-press-select")
        open("선택 취소")
        open("선택")
        for _ in 0..<2 { app.swipeUp() }
        XCTAssertTrue(waitUntil(timeout: 5) { !firstRow[0].exists || firstRow[0].frame.maxY < 0 })
        for _ in 0..<4 where !(firstRow[0].exists && abs(firstRow[0].frame.minY - top) < 1) { app.swipeDown() }
        for isOn in [true, false] {
            firstRow[0].press(forDuration: 0.05, thenDragTo: firstRow[1])
            XCTAssertEqual(firstRow.map(\.isSelected), [isOn, isOn])
        }
        assertText("0장 선택")
        open("선택 취소")
        swipeFromLeftEdge()
        open("여행, 폴더 3 · 27장")
        open("2026.10 제주, 10.01–10.04, 27장")
        open("2일차, 11장")
        open("선택")
        let stack = app.buttons["묶음 5장, 사진, 2026.10.03 · 서귀포, 즐겨찾기"]
        stack.tap()
        assertText("5장 선택 · 15.8MB")
        // 위아래로 시작한 드래그는 스크롤이라 고른 것이 그대로다.
        app.swipeUp()
        app.swipeDown()
        assertText("5장 선택 · 15.8MB")

        let cells = photoButtons.allElementsBoundByIndex
        let row = cells.filter { abs($0.frame.minY - cells[0].frame.minY) < 1 }
        XCTAssertEqual(row.count, 3)
        row[2].press(forDuration: 0.05, thenDragTo: row[0])
        XCTAssertEqual(row.map(\.isSelected), [true, true, true])
        let picked = cells.filter(\.isSelected).count
        capture("selecting")

        // 공유 시트를 열었다 닫으면 다시 공유할 수 있고, 내보내기를 닫아도 고른 사진은 그대로다.
        open("고른 사진 내보내기")
        // 처음에는 각각 저장이 골라져 있어, 이 흐름이 보는 ZIP 하나는 직접 고른다.
        open("ZIP 하나로, 파일 하나로")
        open("ZIP 만들어 저장")
        let share = app.otherElements["ActivityListView"]
        XCTAssertTrue(share.appears(within: 20))
        capture("export-share")
        app.otherElements["PopoverDismissRegion"].firstMatch.tap()
        XCTAssertTrue(app.buttons["설정 다시 고르기"].appears(within: 5))
        XCTAssertTrue(share.disappears(within: 5))
        open("설정 다시 고르기")
        capture("export")
        open("닫기")
        XCTAssertTrue(app.buttons["ZIP 만들어 저장"].disappears(within: 5))

        open("고른 사진 삭제")
        let count = picked + 4
        let confirm = app.buttons["사진 \(count)장 삭제"]
        XCTAssertTrue(confirm.appears(within: 5))
        capture("trash-confirm")
        confirm.tap()
        assertText("사진 \(count)장을 휴지통으로 보냈어요")
        XCTAssertTrue(waitUntil(timeout: 5) { self.photoButtons.count == 7 - picked })
        XCTAssertFalse(stack.exists)
        capture("trashed")

        // 되돌리기는 장 수가 든 작은 확인 창으로 묻는다.
        open("되돌리기")
        let undo = app.buttons["\(count)장 모두 되돌리기"]
        XCTAssertTrue(undo.appears(within: 5))
        capture("undo-confirm")
        undo.tap()
        XCTAssertTrue(stack.appears(within: 5))
        XCTAssertEqual(photoButtons.count, 7)
        XCTAssertTrue(app.buttons["되돌리기"].disappears(within: 5))

        // 새 폴더를 만들어 옮기고 한 번에 되돌린다.
        open("선택")
        stack.tap()
        open("고른 사진 이동")
        open("간직, 6장")
        XCTAssertTrue(app.buttons["간직으로 5장 옮기기"].appears(within: 5))
        open("새 폴더")
        let field = app.textFields["새 폴더 이름"]
        XCTAssertTrue(field.appears(within: 5))
        // 이름을 쓰는 동안에는 고른 간직으로 옮기는 버튼이 없다. 칸이 열리면 바로 쓸 수 있다.
        XCTAssertFalse(app.buttons["간직으로 5장 옮기기"].exists)
        field.typeText("연사")
        app.buttons["만들기"].tap()
        XCTAssertTrue(app.buttons["연사, 0장"].appears(within: 5))
        XCTAssertTrue(app.buttons["연사, 0장"].isSelected)
        capture("move")
        open("연사로 5장 옮기기")
        assertText("사진 5장을 연사 폴더로 옮겼어요")
        XCTAssertTrue(stack.disappears(within: 5))
        XCTAssertEqual(photoButtons.count, 6)
        open("되돌리기")
        open("5장 모두 되돌리기")
        XCTAssertTrue(stack.appears(within: 5))

        // 같은 날짜를 넣으면 새 날짜 아래로 옮겨지고, 되돌리면 제자리로 온다.
        open("선택")
        stack.tap()
        open("고른 사진 날짜와 시간")
        let day = app.datePickers.firstMatch.buttons.matching(NSPredicate(format: "label CONTAINS ' 25일'")).firstMatch
        XCTAssertTrue(day.appears(within: 5))
        day.tap()
        capture("batch-date")
        open("5장 날짜 바꾸기")
        assertText("사진 5장을 2026.10.25로 바꿨어요")
        XCTAssertTrue(app.buttons["묶음 5장, 사진, 2026.10.25 · 서귀포, 즐겨찾기"].appears(within: 5))
        capture("batch-dated")
        open("되돌리기")
        open("5장 모두 되돌리기")
        XCTAssertTrue(stack.appears(within: 5))

        // 다시 버리고 휴지통 화면에서 복구해도 원래 폴더로 돌아온다.
        open("선택")
        stack.tap()
        open("고른 사진 삭제")
        open("사진 5장 삭제")
        for folder in ["2026.10 제주", "여행", "폴더"] { back(to: folder) }
        XCTAssertTrue(app.buttons["여행, 폴더 3 · 22장"].appears(within: 5))
        let trash = app.buttons["휴지통, 버린 사진을 30일 동안 보관해요"]
        scrollTo(trash)
        capture("home-trash")
        trash.tap()
        assertText("30일 남음")
        capture("trash-list")
        photoButtons.firstMatch.tap()
        assertText("1장 선택 · 3.2MB")
        open("모두 선택")
        capture("trash-selecting")
        // 비우기는 알림창으로 묻는다. 서버에 닿지 못하면 곧바로 실패 알림창이 뜨고(앞 알림창이 닫히는 중에 띄운다),
        // 다시 확인을 누르면 확인 알림창이 다시 뜬다. 취소하면 아무것도 지우지 않는다.
        open("고른 사진 비우기")
        assertText("사진 5장을 완전히 지울까요?")
        capture("trash-purge-alert")
        open("완전히 지우기")
        open("다시 확인")
        assertText("사진 5장을 완전히 지울까요?")
        open("취소")
        XCTAssertTrue(app.buttons["고른 사진 복구"].appears(within: 5))
        open("고른 사진 복구")
        open("5장 복구하기")
        assertText("휴지통이 비어 있어요")
        assertText("사진 5장을 복구했어요")
        back(to: "폴더")
        XCTAssertTrue(app.buttons["여행, 폴더 3 · 27장"].appears(within: 5))
    }

    /// 비우기를 확인했을 때, 바로 지우지 않고 24시간 뒤에 지운다고 알리며 휴지통에 남은 시간이 보이고 복구할 수 있어야 한다
    func testPurgeWaitsADay() {
        app.launch()
        openInbox()
        XCTAssertTrue(photoButtons.firstMatch.appears(within: 5))
        open("선택")
        photoButtons.firstMatch.tap()
        open("고른 사진 삭제")
        open("사진 1장 삭제")
        back(to: "폴더")
        let trash = app.buttons["휴지통, 버린 사진을 30일 동안 보관해요"]
        scrollTo(trash)
        trash.tap()
        assertText("30일 남음")
        photoButtons.firstMatch.tap()
        open("고른 사진 비우기")
        assertText("사진 1장을 완전히 지울까요?")
        assertText("24시간 뒤에 원본까지 지워져 되돌릴 수 없어요. 그 전에 복구하면 취소돼요")
        capture("trash-purge-wait-alert")
        open("완전히 지우기")
        assertText("24시간 뒤에 지워요")
        assertText("사진 1장은 24시간 뒤에 완전히 지워져요. 그 전에 복구하면 취소돼요")
        capture("trash-purge-wait-result")
        open("확인")
        assertText("24시간 뒤 완전히 지워짐")
        capture("trash-purge-waiting")
        photoButtons.firstMatch.tap()
        open("고른 사진 복구")
        open("1장 복구하기")
        assertText("휴지통이 비어 있어요")
    }

    /// 글자 크기를 가장 크게 했을 때도, 폴더를 만들고 들어가 사진을 거르고 묶음을 펼칠 수 있어야 한다
    func testLargestTextSize() {
        app.launchArguments = Self.largestText
        app.launch()
        XCTAssertTrue(app.buttons["검색"].appears(within: 5))
        capture("largest-home")
        scrollTo(app.buttons["새 폴더"])
        createFolder("큰 글자", from: "새 폴더")
        scrollTo(app.buttons["큰 글자, 0장"])
        scrollTo(app.buttons["여행, 폴더 3 · 27장"])
        capture("largest-home-folders")

        open("여행, 폴더 3 · 27장")
        open("2026.10 제주, 10.01–10.04, 27장")
        XCTAssertTrue(app.buttons["1일차, 12장"].appears(within: 5))
        capture("largest-folder")
        scrollTo(app.buttons["콩이"])
        app.buttons["콩이"].tap()
        let stack = app.buttons["묶음 5장, 사진, 2026.10.03 · 서귀포, 즐겨찾기"]
        scrollTo(stack)
        stack.tap()
        XCTAssertTrue(app.buttons["묶음 접기"].appears(within: 5))
        capture("largest-folder-stack")
        // 글자가 커져도 접는 버튼이 칸을 벗어나지 않아야 한다.
        let cell = app.buttons["사진, 2026.10.03 · 서귀포"].firstMatch.frame
        XCTAssertTrue(cell.insetBy(dx: -0.5, dy: -0.5).contains(app.buttons["묶음 접기"].frame))

        // 선택 막대 윗줄에 풀기, 날짜, 날짜별이 같이 서도 화면 밖으로 밀리지 않아야 한다.
        open("묶음 접기")
        open("선택")
        stack.tap()
        let unstack = app.buttons["고른 묶음 풀기"]
        XCTAssertTrue(unstack.appears(within: 5))
        capture("largest-selection-unstack")
        let screen = app.windows.firstMatch.frame
        XCTAssertTrue(screen.contains(unstack.frame))
        XCTAssertTrue(screen.contains(app.buttons["고른 사진 날짜와 시간"].frame))
        XCTAssertTrue(screen.contains(app.buttons["날짜별에서 보기"].frame))
        XCTAssertGreaterThanOrEqual(unstack.frame.height, 44)
        XCTAssertTrue(unstack.isEnabled)

        // 글자가 커져 확인 창의 글이 길어져도 지우기 버튼은 화면 안에서 눌려야 하고, 바깥을 누르면 닫힌다.
        open("고른 사진 삭제")
        let confirm = app.buttons["사진 5장 삭제"]
        XCTAssertTrue(confirm.appears(within: 5))
        capture("largest-trash-confirm")
        XCTAssertTrue(confirm.isHittable)
        XCTAssertTrue(screen.contains(confirm.frame))
        tapOutsideDialog()
        XCTAssertTrue(confirm.disappears(within: 5))
        open("선택 취소")
    }

    /// 폴더 카드를 꾹 눌러 지울 때, 시트가 두 길과 수를 보이고 휴지통으로는 확인 창으로 한 번 더 물어야 한다.
    /// 지우면 카드가 사라지고 되돌리면 돌아오며, 폴더만 지우면 안의 사진이 받은 편지함으로 가야 한다.
    /// 받은 편지함에는 폴더 지우기가 없어야 한다
    func testDeleteFolder() {
        app.launch()
        // 폴더 카드의 여행. 위의 "여행, 1개"는 여행 목록으로 가는 칸이다.
        let travel = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '여행, 폴더'")).firstMatch
        XCTAssertTrue(travel.appears(within: 5))
        capture("delete-home-before")

        travel.press(forDuration: 1)
        capture("delete-menu")
        open("폴더 지우기")
        assertText("지우면 여행 목록과 여행 폴더 추천이 사라지고, 안의 사진이 날짜별로 나뉘어 보여요")
        // 버튼 아래 수는 VoiceOver에 버튼의 힌트로 읽혀 글로는 찾지 않는다. 화면을 찍어 본다.
        XCTAssertTrue(app.buttons["폴더만 지우기"].exists)
        capture("delete-sheet")

        app.buttons["안의 것까지 휴지통으로"].tap()
        let all = app.buttons["모두 휴지통으로"]
        XCTAssertTrue(all.appears(within: 5))
        capture("delete-trash-confirm")
        all.tap()
        assertText("여행 폴더를 휴지통으로 보냈어요")
        XCTAssertTrue(travel.disappears(within: 5))
        // 여행 폴더가 없으면 홈의 여행 칸도 없다.
        XCTAssertFalse(app.buttons["여행, 1개"].exists)
        capture("deleted-trash")

        app.buttons["되돌리기"].firstMatch.tap()
        let undo = app.buttons["27장 모두 되돌리기"]
        XCTAssertTrue(undo.appears(within: 5))
        capture("delete-undo-confirm")
        undo.tap()
        XCTAssertTrue(travel.appears(within: 5))
        capture("delete-undone")

        let keep = app.buttons["간직, 6장"]
        XCTAssertTrue(keep.appears(within: 5))
        keep.press(forDuration: 1)
        open("폴더 지우기")
        XCTAssertTrue(app.buttons["폴더만 지우기"].appears(within: 5))
        capture("delete-sheet-keep")
        app.buttons["폴더만 지우기"].tap()
        assertText("간직 폴더를 지웠어요")
        XCTAssertTrue(keep.disappears(within: 5))
        XCTAssertTrue(app.buttons["받은 편지함 16장, 아직 폴더에 안 넣은 사진이에요"].appears(within: 5))
        capture("deleted-remove")

        open("아카이브, 8장")
        open("더 보기")
        XCTAssertTrue(app.buttons["폴더 지우기"].appears(within: 5))
        capture("delete-in-folder-menu")
    }

    /// 폴더째 버린 것은 휴지통에 폴더 칸 하나로 보이고, 열어서 복구하면 원래 모양으로 돌아오며 그 복구도 되돌릴 수 있어야 한다
    func testTrashFolderCell() {
        app.launch()
        // 폴더 카드의 여행. 위의 "여행, 1개"는 여행 목록으로 가는 칸이다.
        let travel = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '여행, 폴더'")).firstMatch
        XCTAssertTrue(travel.appears(within: 5))
        travel.press(forDuration: 1)
        open("폴더 지우기")
        app.buttons["안의 것까지 휴지통으로"].tap()
        open("모두 휴지통으로")
        XCTAssertTrue(travel.disappears(within: 5))

        let trash = app.buttons["휴지통, 버린 사진을 30일 동안 보관해요"]
        scrollTo(trash)
        trash.tap()
        // 폴더 칸의 사진은 낱장 그리드에 겹쳐 보이지 않는다.
        let cell = app.buttons["여행, 폴더 3 · 27장, 30일 남음"]
        XCTAssertTrue(cell.appears(within: 5))
        XCTAssertEqual(photoButtons.count, 0)
        capture("trash-folder-cell")

        cell.tap()
        XCTAssertTrue(photoButtons.firstMatch.appears(within: 5))
        capture("trash-folder-inside")
        open("여행 폴더 복구")
        assertText("여행 폴더를 복구할까요?")
        assertText("하위 폴더 3개와 사진 27장도 함께 복구해요")
        capture("trash-folder-restore-alert")
        open("복구")
        assertText("여행 폴더를 복구했어요")
        assertText("휴지통이 비어 있어요")
        capture("trash-folder-restored")

        // 복구를 되돌리면 같은 칸으로 휴지통에 돌아온다.
        app.buttons["되돌리기"].firstMatch.tap()
        open("27장 모두 되돌리기")
        XCTAssertTrue(cell.appears(within: 5))

        // 칸째 비우기는 휴지통 비우기와 같은 확인을 거친다.
        cell.tap()
        open("여행 폴더 비우기")
        assertText("사진 27장을 완전히 지울까요?")
        assertText("24시간 뒤에 원본까지 지워져 되돌릴 수 없어요. 그 전에 복구하면 취소돼요")
        capture("trash-folder-purge-alert")
        open("취소")
        XCTAssertTrue(app.buttons["여행 폴더 복구"].appears(within: 5))
    }
}
