import Network
import XCTest

/// 로컬 서버(`api/`의 `npm run dev`)를 끄고 켜며 보는 흐름. Local 빌드(ChaenpicsLocal 스킴)에서만 돈다.
/// 서버를 직접 끌 수 없어서, 앱과 서버 사이에 끄고 켤 수 있는 중계(`SwitchableRelay`)를 두고 앱이 그 주소를 쓰게 한다.
///
/// ```
/// TEST_RUNNER_CHAENPICS_UPSTREAM_PORT=8787 xcodebuild -scheme ChaenpicsLocal ... test
/// ```
/// 값이 없으면(목데이터로 도는 Chaenpics 스킴) 건너뛴다. 서버의 사진 값을 바꾸고, 끝날 때 되돌린다.
final class ServerUITests: AppUITestCase {
    private var relay: SwitchableRelay!

    override func setUp() async throws {
        try await super.setUp()
        guard let text = ProcessInfo.processInfo.environment["CHAENPICS_UPSTREAM_PORT"], let upstream = UInt16(text) else {
            throw XCTSkip("로컬 서버 포트(TEST_RUNNER_CHAENPICS_UPSTREAM_PORT)가 없어 건너뛴다")
        }
        // 테스트마다 다른 주소라 앞의 테스트가 받아 둔 목록은 앱이 지운다(`LibraryCache.claim`).
        relay = SwitchableRelay(port: UInt16.random(in: 20_000...40_000), upstream: upstream)
        try relay.start()
        app.launchEnvironment["CHAENPICS_API_BASE_URL"] = "http://localhost:\(relay.port)"
    }

    override func tearDown() async throws {
        relay?.stop()
        try await super.tearDown()
    }

    private var inbox: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '받은 편지함 '")).firstMatch
    }

    /// 끝난 기준: 서버를 끈 채 앱을 다시 켜도 받아 둔 폴더와 썸네일이 보이고, 그렇다고 알린다. 받지 못한 큰 사진은 그렇다고 알리고
    /// 다시 불러오게 한다. 서버를 켜고 다시 연결하면 알림이 사라진다.
    func testServerOffShowsSavedLibraryUntilReconnected() {
        app.launch()
        XCTAssertTrue(inbox.appears(within: 15))
        inbox.tap()
        XCTAssertTrue(photoButtons.firstMatch.appears(within: 10))

        relay.stop()
        app.terminate()
        app.launch()
        XCTAssertTrue(inbox.appears(within: 15))
        let offline = app.staticTexts["서버에 닿지 못해 폰에 받아 둔 목록을 보여 줘요. 연결되면 바꿀 수 있어요"]
        XCTAssertTrue(offline.appears(within: 10))
        inbox.tap()
        XCTAssertTrue(photoButtons.firstMatch.appears(within: 10))
        capture("server-off-cache")
        // 큰 사진은 아직 받은 적이 없어 받지 못했다고 알리고, 서버가 돌아오면 그 자리에서 다시 받는다.
        photoButtons.firstMatch.tap()
        let retry = app.buttons["사진 다시 불러오기"]
        XCTAssertTrue(retry.appears(within: 15))
        capture("server-off-photo")

        XCTAssertNoThrow(try relay.start())
        retry.tap()
        XCTAssertTrue(retry.disappears(within: 10))
        app.buttons["다시 연결"].tap()
        XCTAssertTrue(offline.disappears(within: 10))
    }

    /// 끝난 기준: 서버가 꺼져 보내지 못한 즐겨찾기는 몰래 보내지 않고 알린다. 서버를 켜고 다시 보내면 저장되고, 앱을 다시 켜도 남는다.
    func testUnsentFavoriteIsResentAndSurvivesRestart() {
        app.launch()
        discardLeftovers()
        XCTAssertTrue(inbox.appears(within: 15))
        inbox.tap()
        XCTAssertTrue(photoButtons.firstMatch.appears(within: 10))
        photoButtons.firstMatch.tap()
        // 별의 이름이 지금 상태다. 켜져 있으면 "즐겨찾기 해제"다.
        let star = app.navigationBars.buttons.matching(NSPredicate(format: "label IN {'즐겨찾기', '즐겨찾기 해제'}")).firstMatch
        XCTAssertTrue(star.appears(within: 10))
        let wasFavorite = star.label == "즐겨찾기 해제"

        relay.stop()
        star.tap()
        let unsent = app.staticTexts["보내지 못한 변경 1개가 있어요"]
        // 답을 못 받으면 두 번 더 보내 보고(1초, 3초 쉼) 실패로 알린다.
        XCTAssertTrue(unsent.appears(within: 20))
        capture("unsent-favorite")

        XCTAssertNoThrow(try relay.start())
        app.buttons["보기"].tap()
        XCTAssertTrue(app.staticTexts["즐겨찾기 바꾸기"].appears(within: 10))
        capture("pending-sheet")
        app.buttons["다시 보내기"].tap()
        XCTAssertTrue(app.staticTexts["보냈어요"].appears(within: 15))
        XCTAssertTrue(app.staticTexts["남은 변경이 없어요"].exists)
        app.buttons["닫기"].tap()
        XCTAssertTrue(unsent.disappears(within: 5))

        app.terminate()
        app.launch()
        XCTAssertTrue(inbox.appears(within: 15))
        inbox.tap()
        XCTAssertTrue(photoButtons.firstMatch.appears(within: 10))
        photoButtons.firstMatch.tap()
        XCTAssertTrue(star.appears(within: 10))
        XCTAssertTrue(waitUntil(timeout: 5) { (star.label == "즐겨찾기 해제") != wasFavorite })

        // 서버의 값을 처음대로 돌린다.
        star.tap()
        XCTAssertTrue(waitUntil(timeout: 10) { star.isSelected == wasFavorite })
    }

    /// 같은 시뮬레이터를 쓴 앞의 실행이 남긴 변경이 있으면 버린다. 다시 보내면 누가 남겼는지 모르는 변경이 이 서버에 들어간다.
    private func discardLeftovers() {
        let notice = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '보내지 못한 변경 '")).firstMatch
        guard notice.appears(within: 3) else { return }
        app.buttons["보기"].tap()
        let discard = app.buttons["버리기"].firstMatch
        for _ in 0..<10 where discard.appears(within: 3) {
            // 첫 카드의 버리기를 누르면 같은 카드에 확인 버튼(버리기)이 나온다.
            discard.tap()
            discard.tap()
            XCTAssertTrue(app.staticTexts["변경을 버렸어요"].appears(within: 5))
        }
        app.buttons["닫기"].tap()
        XCTAssertTrue(notice.disappears(within: 5))
    }
}

/// 앱과 로컬 서버 사이의 TCP 중계. 끄면 열린 연결도 모두 끊어서 앱에는 서버가 꺼진 것처럼 보인다.
final class SwitchableRelay: @unchecked Sendable {
    let port: UInt16
    private let upstream: UInt16
    private let queue = DispatchQueue(label: "SwitchableRelay")
    private var listener: NWListener?
    private var connections: [NWConnection] = []

    init(port: UInt16, upstream: UInt16) {
        self.port = port
        self.upstream = upstream
    }

    struct NotListening: Error {}

    /// 연결을 받을 준비가 끝나야 돌아온다. 준비하지 못하면 던진다. 그대로 누르면 앱은 아직 꺼진 서버를 본다.
    func start() throws {
        let parameters = NWParameters.tcp
        // 끈 뒤 같은 포트로 다시 연다.
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        let settled = DispatchSemaphore(value: 0)
        let isReady = LockedFlag()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                isReady.set()
                settled.signal()
            case .failed, .cancelled: settled.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] client in self?.relay(client) }
        listener.start(queue: queue)
        _ = settled.wait(timeout: .now() + 5)
        guard isReady.value else {
            listener.cancel()
            throw NotListening()
        }
        queue.sync { self.listener = listener }
    }

    func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            connections.forEach { $0.cancel() }
            connections = []
        }
    }

    /// `queue`에서 불린다.
    private func relay(_ client: NWConnection) {
        let server = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: upstream)!, using: .tcp)
        connections += [client, server]
        client.start(queue: queue)
        server.start(queue: queue)
        pipe(from: client, to: server)
        pipe(from: server, to: client)
    }

    private func pipe(from source: NWConnection, to target: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            if let data, !data.isEmpty { target.send(content: data, completion: .contentProcessed { _ in }) }
            if isComplete || error != nil {
                target.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
                return
            }
            self?.pipe(from: source, to: target)
        }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isSet = false

    var value: Bool { lock.withLock { isSet } }
    func set() { lock.withLock { isSet = true } }
}
