import XCTest

/// 앱을 켜서 손가락으로 눌러 보는 테스트가 같이 쓰는 동작. 무엇을 여기서 보는지는 `.claude/review-profile.md`에 있다.
@MainActor
class AppUITestCase: XCTestCase {
    let app = XCUIApplication()

    static let largestText = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]

    override func setUp() async throws {
        continueAfterFailure = false
        // 폰에서 사진을 계산하는 분석(`AnalysisRunner.disabledKey`)을 끈다. 목데이터 저장소의 읽기와 실패 횟수를 화면 대신 써 버린다.
        app.launchEnvironment["CHAENPICS_ANALYSIS_OFF"] = "1"
        // 사진 칸 크기는 앱에 남는 설정이라, 앞선 실행이 남긴 단계 대신 세 칸으로 시작한다.
        app.launchEnvironment["CHAENPICS_GRID_COLUMNS"] = "3"
        // 되돌리기 알림은 5초 뒤 저절로 사라진다. 화면 테스트는 그보다 느리게 누를 수 있어 늘린다. 사라지는 때는 단위 테스트가 본다.
        app.launchEnvironment["CHAENPICS_NOTICE_SECONDS"] = "60"
    }

    /// 그리드의 칸.
    var photoButtons: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label CONTAINS ', 2026.'"))
    }

    func open(_ label: String) {
        let button = app.buttons[label].firstMatch
        // 작은 화면에서는 아래쪽 칸이 스크롤하기 전까지 만들어지지 않는다.
        if !button.appears(within: 5) {
            for _ in 0..<4 where !button.exists { app.swipeUp() }
        }
        XCTAssertTrue(button.exists, label)
        button.tap()
    }

    /// 정리 탭의 분류 카드. 한 줄로 옆으로 넘기는 줄이라 화면 밖의 카드는 그 줄을 왼쪽으로 쓸어 꺼낸다.
    /// 버튼에서 나온 작은 확인 창을 바깥을 눌러 닫는다. 취소 버튼이 없는 창이다.
    func tapOutsideDialog() {
        let outside = app.otherElements["PopoverDismissRegion"].firstMatch
        if outside.exists { outside.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap() }
    }

    func openCleanupKind(_ label: String) {
        let card = app.buttons[label].firstMatch
        XCTAssertTrue(card.appears(within: 5), label)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<3 where !app.frame.contains(card.frame) {
            let y = card.frame.midY
            // 오른쪽 밖이면 왼쪽으로, 왼쪽 밖이면 오른쪽으로 쓴다.
            let (from, to) = card.frame.minX > app.frame.midX ? (0.8, 0.2) : (0.2, 0.8)
            origin.withOffset(CGVector(dx: app.frame.width * from, dy: y))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: app.frame.width * to, dy: y)))
        }
        XCTAssertTrue(app.frame.contains(card.frame), label)
        card.tap()
    }

    func openInbox() { open("받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요") }

    /// 시스템 뒤로 버튼. VoiceOver 이름이 앞 화면의 제목이라, 그 이름으로 어디로 돌아가는지도 함께 본다.
    func back(to origin: String) {
        let button = app.navigationBars.buttons[origin]
        XCTAssertTrue(button.appears(within: 5), origin)
        button.tap()
    }

    func assertText(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts[text].appears(within: 5), text, file: file, line: line)
    }

    /// 화면에 멈춰 선 사진. XCUITest는 화면 밖에 미리 그려 둔 옆 장도 세므로 자리가 맞을 때까지 기다린다.
    @discardableResult
    func page(_ position: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let page = app.buttons.matching(NSPredicate(format: "value == %@", position)).firstMatch
        let isSettled = waitUntil(timeout: 8) { page.exists && abs(page.frame.minX) < 0.5 }
        XCTAssertTrue(isSettled, position, file: file, line: line)
        return page
    }

    /// 위젯을 누른 것처럼 주소로 앱을 연다. 테스트에서 열면 iOS가 "열겠습니까?"를 묻는데, 위젯을 누를 때는 묻지 않는다.
    func openWidgetLink(_ string: String) {
        XCUIDevice.shared.system.open(URL(string: string)!)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let openButton = springboard.buttons.matching(NSPredicate(format: "label IN {'열기', 'Open'}")).firstMatch
        if openButton.appears(within: 3) { openButton.tap() }
    }

    func swipeFromLeftEdge() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
    }

    func createFolder(_ name: String, from button: String) {
        open(button)
        let field = app.textFields["새 폴더 이름"]
        XCTAssertTrue(field.appears(within: 5))
        // 누르지 않고 바로 쓴다. 시트가 열리면 입력창에 커서가 있어야 한다.
        field.typeText(name)
        app.buttons["만들기"].tap()
        XCTAssertTrue(field.disappears(within: 5))
    }

    /// 사진 화면의 아래 막대 위쪽 끝. 그 밑의 칸은 보여도 누르면 막대의 버튼이 눌린다. 막대가 없거나 시트에 가렸으면 화면 끝.
    var bottomBarTop: CGFloat {
        let toggle = app.buttons.matching(NSPredicate(format: "label == '정보 보기' OR label == '정보 닫기'")).firstMatch
        return toggle.exists && toggle.isHittable ? toggle.frame.minY : app.frame.maxY
    }

    func scrollTo(_ element: XCUIElement, in scroll: XCUIElement? = nil) {
        for _ in 0..<12 where !element.isHittable || element.frame.maxY > bottomBarTop {
            // 작은 화면에서는 한 번에 지나칠 수 있어, 위로 지나갔으면 천천히 되돌린다.
            if element.exists, element.frame.maxY < app.frame.midY {
                (scroll ?? app).swipeDown(velocity: .slow)
            } else {
                (scroll ?? app).swipeUp()
            }
        }
        XCTAssertTrue(element.isHittable && element.frame.maxY <= bottomBarTop, element.debugDescription)
    }

    /// 손가락이 화면을 끄는 동안 `at`초에 화면을 찍는다. 다 움직인 뒤 돌려준다. 자리는 화면 비율이다.
    /// 확대 전환이 줄이는 화면은 접근성 자리가 바뀌지 않아, 줄었는지는 찍은 화면으로 본다.
    func screenshotWhileDragging(through points: [(x: CGFloat, y: CGFloat, time: Double)], liftAt: Double, at: Double) -> UIImage {
        let size = app.frame.size
        let finger = TouchSynthesis.Finger(
            moves: points.map { (CGPoint(x: size.width * $0.x, y: size.height * $0.y), $0.time) }, liftAt: liftAt
        )
        let done = XCTestExpectation(description: "끌기")
        TouchSynthesis.performInBackground([finger], done: done)
        Thread.sleep(forTimeInterval: at)
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "while-dragging"
        attachment.lifetime = .keepAlways
        add(attachment)
        _ = XCTWaiter.wait(for: [done], timeout: liftAt + 10)
        return shot.image
    }

    /// 한 손가락이 먼저 닿아 `lead`(pt)만큼 움직인 뒤 둘째 손가락이 닿아 가로로 벌린다. 첫 손가락은 0.08초 동안 움직이고 둘째는 0.1초에 닿는다.
    /// XCTest 합성은 늦게 닿는 손가락을 닿자마자 한 번 뗐다 다시 대고, 첫 손가락보다 0.13~0.19초 늦게 닿게 해 사람 손과 같지 않다.
    /// 먼저 시작한 한 손가락 동작이 손가락을 가져가는지만 보고, 차례로 닿는 순서 자체는 `TwoFingerPinchTests`가 가짜 손가락으로 본다.
    func pinchAfterFirstFingerMoves(_ lead: CGVector) {
        let x = app.frame.width / 2, y = app.frame.height * 0.45
        func spread(_ from: CGPoint, by dx: CGFloat) -> [(point: CGPoint, time: Double)] {
            (1...10).map { (CGPoint(x: from.x + dx * CGFloat($0) / 10, y: from.y), 0.12 + 0.05 * Double($0)) }
        }
        let first = CGPoint(x: x - 30 + lead.dx, y: y + lead.dy)
        let second = CGPoint(x: x + 30 + lead.dx, y: y + lead.dy)
        XCTAssertTrue(TouchSynthesis.perform([
            .init(moves: (0...4).map { (CGPoint(x: x - 30 + lead.dx * CGFloat($0) / 4, y: y + lead.dy * CGFloat($0) / 4), 0.02 * Double($0)) }
                + spread(first, by: -100), liftAt: 0.7),
            .init(moves: [(second, 0.1)] + spread(second, by: 100), liftAt: 0.7),
        ]))
    }

    /// 찍은 화면의 한 점의 색(0...255). 자리는 화면 비율이다.
    func color(of image: UIImage, x: CGFloat, y: CGFloat) -> [Int] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let point = CGPoint(x: image.size.width * image.scale * x, y: image.size.height * image.scale * y)
        context.draw(image.cgImage!, in: CGRect(
            x: -point.x, y: point.y - image.size.height * image.scale + 1,
            width: image.size.width * image.scale, height: image.size.height * image.scale
        ))
        return pixel.prefix(3).map(Int.init)
    }

    func capture(_ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

/// `waitForExistence`와 `XCTNSPredicateExpectation`은 1초를 쉬고 처음 봐서, 이미 나온 요소도 1초씩 기다린다.
@MainActor
func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() {
        guard Date.now < deadline else { return false }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return true
}

extension XCUIElement {
    func appears(within timeout: TimeInterval) -> Bool { waitUntil(timeout: timeout) { exists } }
    func disappears(within timeout: TimeInterval) -> Bool { waitUntil(timeout: timeout) { !exists } }
}
