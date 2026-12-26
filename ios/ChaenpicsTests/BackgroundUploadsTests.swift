import Foundation
import Testing
@testable import Chaenpics

/// 백그라운드 세션의 장부와 요청. 세션 자체(앱을 깨우고 다시 띄우기)는 시뮬레이터의 단위 테스트로 재현할 수 없어 여기서 보지 않는다.
struct BackgroundUploadsTests {
    private let signed = SignedPut(
        method: "PUT",
        url: URL(string: "https://r2.test/bucket/original/abc.heic?X-Amz-Signature=secret&X-Amz-Expires=300")!,
        headers: ["if-none-match": "*", "content-type": "image/heic"]
    )

    // MARK: 장부

    @Test("같은 파일을 두 번 요청하면 하나만 보내고, 끝나면 둘 다 그 결과를 받아야 한다")
    func sameKeyIsSentOnce() {
        var book = TransferBook<String>()
        #expect(book.claim("k", id: UUID(), waiter: "a") == .start)
        book.started("k", taskId: 1)
        #expect(book.claim("k", id: UUID(), waiter: "b") == .joined)
        #expect(book.complete("k", taskId: 1, status: 200) == ["a", "b"])
        #expect(book.isEmpty)
    }

    @Test("기다리는 쪽이 떠난 뒤 성공한 PUT은 남겨 두었다가 다음 요청에 내주고, 실패는 남기지 않아야 한다")
    func finishedWhileAwayIsKept() {
        var book = TransferBook<String>()
        let first = UUID()
        _ = book.claim("ok", id: first, waiter: "a")
        book.started("ok", taskId: 1)
        #expect(book.leave("ok", id: first) == "a")
        #expect(book.complete("ok", taskId: 1, status: 200).isEmpty)
        #expect(book.claim("ok", id: UUID(), waiter: "b") == .finished(status: 200))
        #expect(book.claim("ok", id: UUID(), waiter: "c") == .start, "한 번 내준 결과는 다시 쓰지 않는다")

        // 서명이 만료된 403은 남기지 않는다. 남기면 새 주소로 보내지 않고 같은 403을 받는다.
        let expired = UUID()
        _ = book.claim("old", id: expired, waiter: "d")
        book.started("old", taskId: 2)
        _ = book.leave("old", id: expired)
        #expect(book.complete("old", taskId: 2, status: 403).isEmpty)
        #expect(book.claim("old", id: UUID(), waiter: "e") == .start)
    }

    @Test("앱을 다시 열었을 때 세션에 남은 PUT은 새로 보내지 않고 그 결과를 기다려야 한다")
    func adoptedTaskIsJoined() {
        var book = TransferBook<String>()
        book.adopt("k", taskId: 7)
        #expect(book.claim("k", id: UUID(), waiter: "a") == .joined)
        #expect(book.complete("k", taskId: 7, status: 412) == ["a"])
    }

    @Test("앱이 없는 사이 끝나 장부에 없던 PUT도 성공이면 남겨야 한다")
    func completedBeforeAdoptIsKept() {
        var book = TransferBook<String>()
        #expect(book.complete("k", taskId: 3, status: 200).isEmpty)
        #expect(book.claim("k", id: UUID(), waiter: "a") == .finished(status: 200))
    }

    @Test("설정이 바뀌어 다시 보내면 옛 PUT의 끝은 새 PUT을 기다리는 쪽에 가지 않아야 한다")
    func oldTaskAfterRestartIsIgnored() {
        var book = TransferBook<String>()
        _ = book.claim("k", id: UUID(), waiter: "old")
        book.started("k", taskId: 1)
        #expect(book.forgetRunning() == ["old"])
        #expect(book.claim("k", id: UUID(), waiter: "new") == .start)
        book.started("k", taskId: 2)
        #expect(book.complete("k", taskId: 1, status: nil).isEmpty, "취소된 옛 task")
        #expect(book.complete("k", taskId: 2, status: 200) == ["new"])
    }

    // MARK: 요청

    @Test("와이파이에서만이면 셀룰러를 막고, 받은 메서드와 헤더를 그대로 쓰며 로그인 헤더는 붙이지 않아야 한다")
    func requestFollowsWifiSetting() {
        let wifiOnly = BackgroundUploads.request(signed, wifiOnly: true)
        #expect(!wifiOnly.allowsCellularAccess)
        #expect(wifiOnly.httpMethod == "PUT")
        #expect(wifiOnly.url == signed.url)
        #expect(wifiOnly.value(forHTTPHeaderField: "if-none-match") == "*")
        #expect(wifiOnly.value(forHTTPHeaderField: "content-type") == "image/heic")
        #expect(wifiOnly.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(BackgroundUploads.request(signed, wifiOnly: false).allowsCellularAccess)
    }

    @Test("다른 서버의 같은 파일은 키가 달라, 그 서버로 가던 PUT의 결과를 이 서버의 업로드에 내주지 않아야 한다")
    func otherBucketIsOtherKey() {
        // 서명된 주소는 `{R2_S3_ENDPOINT}/{버킷}/{키}`다(api/src/storage.ts). 같은 계정이어도 버킷이 경로에 들어간다.
        let staging = BackgroundUploads.key(URL(string: "https://r2.test/photos-staging/originals/abc.heic?X-Amz-Signature=s")!)
        let prod = BackgroundUploads.key(URL(string: "https://r2.test/photos-prod/originals/abc.heic?X-Amz-Signature=p")!)
        #expect(staging != prod)
        var book = TransferBook<String>()
        // staging 앱이 보내던 PUT이 prod 앱이 깔린 뒤에 끝났다.
        #expect(book.complete(staging, taskId: 1, status: 200).isEmpty)
        #expect(book.claim(prod, id: UUID(), waiter: "a") == .start)
    }

    @Test("iOS가 task와 함께 남기는 키에는 서명을 넣지 않아야 한다")
    func keyHasNoSignature() {
        #expect(BackgroundUploads.key(signed.url) == "/bucket/original/abc.heic")
    }

    @Test("연결 오류는 코드만 남기고, 취소는 취소로, 응답은 상태 코드로 옮겨야 한다")
    func resultMapping() throws {
        #expect(throws: CancellationError.self) { try BackgroundUploads.result(status: nil, error: URLError(.cancelled)).get() }
        #expect(throws: APIError.unreachable(.networkConnectionLost)) {
            try BackgroundUploads.result(status: nil, error: URLError(.networkConnectionLost)).get()
        }
        #expect(try BackgroundUploads.result(status: 403, error: nil).get() == 403)
        #expect(throws: APIError.invalidResponse(status: 0)) { try BackgroundUploads.result(status: nil, error: nil).get() }
    }

    /// 세션이 task 하나를 끝냈다고 알린다. 장부에 없는 task라 결과는 버려진다.
    private func deliverEvent(_ uploads: BackgroundUploads) {
        let task = URLSession.shared.dataTask(with: URL(string: "https://r2.test/none")!)
        uploads.urlSession(.shared, task: task, didCompleteWithError: nil)
    }

    private func settle(_ calls: CallCount, until expected: Int) async {
        for _ in 0..<40 where calls.value < expected { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .milliseconds(100))
    }

    @Test("세션이 이벤트를 다 넘긴 뒤에 completion handler가 와도 한 번은 불러야 한다", arguments: [true, false])
    func eventsHandlerIsCalledInEitherOrder(finishedFirst: Bool) async {
        let uploads = BackgroundUploads(identifier: "test-events-\(UUID().uuidString)", wifiOnly: { false })
        let calls = CallCount()
        let handler = { calls.add() }
        deliverEvent(uploads)
        if finishedFirst {
            uploads.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
            uploads.handleEvents(handler)
        } else {
            uploads.handleEvents(handler)
            uploads.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
        }
        // 메인 스레드에서 부른다.
        await settle(calls, until: 1)
        #expect(calls.value == 1)
        // 다음 이벤트 없이 또 끝났다고 해도 다시 부르지 않는다.
        uploads.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
        await settle(calls, until: 2)
        #expect(calls.value == 1)
    }

    @Test("넘긴 이벤트 없이 끝났다는 알림만 남았으면 다음 깨움의 handler를 이벤트를 받기 전에 부르지 않아야 한다")
    func staleFinishDoesNotCallNextHandlerEarly() async {
        let uploads = BackgroundUploads(identifier: "test-events-\(UUID().uuidString)", wifiOnly: { false })
        let calls = CallCount()
        // 지난 깨움: handler 없이 끝났다는 알림만 왔다.
        uploads.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)

        // 이번 깨움: handler가 먼저 오고, 이벤트는 그 뒤에 온다.
        uploads.handleEvents { calls.add() }
        await settle(calls, until: 1)
        #expect(calls.value == 0, "이벤트를 받기 전에 부르면 iOS가 앱을 일찍 재운다")

        deliverEvent(uploads)
        uploads.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
        await settle(calls, until: 1)
        #expect(calls.value == 1)
    }

    @Test("처음에는 와이파이에서만 올려야 한다")
    func wifiOnlyByDefault() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: UploadSettings.wifiOnlyKey)
        defer { defaults.set(saved, forKey: UploadSettings.wifiOnlyKey) }
        defaults.removeObject(forKey: UploadSettings.wifiOnlyKey)
        #expect(UploadSettings.wifiOnly)
        defaults.set(false, forKey: UploadSettings.wifiOnlyKey)
        #expect(!UploadSettings.wifiOnly)
    }
}

private final class CallCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
