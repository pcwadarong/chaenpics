import Foundation

/// R2로 가는 PUT을 백그라운드 `URLSession`으로 보낸다. 앱이 멈추거나 시스템이 앱을 꺼도 iOS가 이어 보내고,
/// 끝나면 앱을 깨워 결과를 넘긴다(`handleEventsForBackgroundURLSession`).
///
/// 백그라운드 세션은 파일에서만 올릴 수 있다. 큐가 사진 앱에서 꺼낸 사본(`UploadQueue`의 `files/`)을 그대로 보내고,
/// 그 사본은 `POST /photos`가 끝날 때까지 지우지 않는다. 사진 앱의 파일은 건드리지 않는다.
///
/// 사용자가 앱 전환기에서 앱을 쓸어 올려 끄면 iOS가 이 세션의 PUT도 모두 멈춘다. 그때는 다시 열 때 큐가 처음부터 다시 보낸다.
final class BackgroundUploads: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let identifier = "com.pcwadarong.chaenpics.uploads"
    /// 앱에 하나만 둔다. 같은 이름의 세션을 둘 만들면 iOS가 결과를 어느 쪽에 줄지 정하지 않는다.
    static let shared = BackgroundUploads(identifier: identifier)

    private let lock = NSLock()
    private var book = TransferBook<Waiter>()
    private var session: URLSession!
    /// 앱을 깨운 이벤트를 다 넘긴 뒤 불러야 하는 것. iOS가 앱의 화면을 다시 찍고 앱을 재운다.
    private var eventsHandler: (() -> Void)?
    /// 세션이 이벤트를 다 넘겼는데 handler가 아직 오지 않았다. 순서가 바뀌어도 handler를 한 번은 부른다.
    private var eventsFinished = false
    /// 지난 "다 넘겼다" 뒤로 세션이 넘긴 이벤트가 있다. 넘긴 것 없이 끝났다는 알림은 이번 깨움의 것이 아니라
    /// `eventsFinished`로 남기지 않는다. 남기면 다음 깨움의 handler를 이벤트를 받기 전에 불러 앱이 일찍 재워진다.
    private var deliveredSinceFinish = false
    /// 지난번에 보내다 만 PUT을 장부에 올리는 일. 끝나기 전에 PUT을 받으면 같은 파일을 두 번 보낸다.
    private var adopted: Task<Void, Never>!
    private let wifiOnly: @Sendable () -> Bool

    init(identifier: String, wifiOnly: @escaping @Sendable () -> Bool = { UploadSettings.wifiOnly }) {
        self.wifiOnly = wifiOnly
        super.init()
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        // 서명된 주소와 응답을 폰에 남기지 않는다.
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // 셀룰러는 요청마다 정한다(`allowsCellularAccess`). 세션이 막으면 요청에서 열 수 없다.
        configuration.allowsCellularAccess = true
        // 앱이 켜져 있을 때 바로 보낸다. 앱이 백그라운드에서 만든 요청은 iOS가 알아서 미룬다.
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        adopted = Task { [self] in
            for task in await session.allTasks {
                guard let key = task.taskDescription else { continue }
                lock.withLock {
                    // 그새 끝난 task는 `didCompleteWithError`가 이미 장부에 남겼다.
                    if task.state != .completed { book.adopt(key, taskId: task.taskIdentifier) }
                }
            }
        }
    }

    /// 앱 델리게이트가 받은 completion handler. 세션이 이벤트를 다 넘기면 부른다.
    func handleEvents(_ handler: @escaping () -> Void) {
        let finished = lock.withLock {
            defer { eventsFinished = false }
            if !eventsFinished { eventsHandler = handler }
            return eventsFinished
        }
        if finished { Self.callOnMain(handler) }
    }

    /// 서명된 요청을 받은 그대로 보낸다. 같은 파일이 이미 가는 중이면 새로 보내지 않고 그 결과를 기다린다.
    /// 기다리는 쪽이 취소돼도 PUT은 멈추지 않는다. 그 사이 끝나면 다음에 같은 파일을 요청할 때 결과를 내준다.
    func put(_ signed: SignedPut, file: URL) async throws -> Int {
        await adopted.value
        let key = Self.key(signed.url)
        let request = Self.request(signed, wifiOnly: wifiOnly())
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: Waiter) in
                switch lock.withLock({ () -> Next in
                    // 이미 취소됐으면 장부에 올리지 않는다. 올린 뒤에 취소되면 아래 `onCancel`이 꺼낸다.
                    if Task.isCancelled { return .cancelled }
                    switch book.claim(key, id: id, waiter: continuation) {
                    case let .finished(status): return .finished(status)
                    case .joined: return .wait
                    case .start:
                        let task = session.uploadTask(with: request, fromFile: file)
                        task.taskDescription = key
                        book.started(key, taskId: task.taskIdentifier)
                        return .send(task)
                    }
                }) {
                case .cancelled: continuation.resume(throwing: CancellationError())
                case let .finished(status): continuation.resume(returning: status)
                case .wait: break
                case let .send(task): task.resume()
                }
            }
        } onCancel: {
            lock.withLock { book.leave(key, id: id) }?.resume(throwing: CancellationError())
        }
    }

    private typealias Waiter = CheckedContinuation<Int, any Error>
    private enum Next {
        case cancelled, finished(Int), wait, send(URLSessionUploadTask)
    }

    /// 와이파이 설정이 바뀌었다. 가는 PUT을 모두 멈춰, 큐가 새 설정으로 다시 보내게 한다.
    /// 기다리던 쪽은 취소로 끝난다. 큐는 그 사진을 꺼낸 단계로 두고, 다음 `run`에서 서명된 주소부터 다시 받는다.
    func cancelAll() async {
        await adopted.value
        let waiters = lock.withLock { book.forgetRunning() }
        for task in await session.allTasks { task.cancel() }
        for waiter in waiters { waiter.resume(throwing: CancellationError()) }
    }

    // MARK: 요청

    /// 장부의 키. 서명이 든 쿼리는 빼고 경로만 쓴다. iOS가 task와 함께 디스크에 남기는 값이다.
    static func key(_ url: URL) -> String {
        url.path(percentEncoded: true)
    }

    static func request(_ signed: SignedPut, wifiOnly: Bool) -> URLRequest {
        var request = URLRequest(url: signed.url)
        request.httpMethod = signed.method
        // 로그인 헤더는 넣지 않는다. R2는 서명된 주소에 Authorization이 같이 오면 거절한다.
        for (name, value) in signed.headers { request.setValue(value, forHTTPHeaderField: name) }
        // 와이파이에서만이면 셀룰러에서는 보내지 않고 기다린다. 백그라운드 세션은 연결이 없다고 실패하지 않는다.
        request.allowsCellularAccess = !wifiOnly
        return request
    }

    /// 세션이 끝낸 task의 결과. 연결 오류는 코드만 남긴다(`failingURL`에 서명된 주소가 있다).
    static func result(status: Int?, error: (any Error)?) -> Result<Int, any Error> {
        if let error = error as? URLError {
            return .failure(error.code == .cancelled ? CancellationError() : APIError.unreachable(error.code))
        }
        if error != nil { return .failure(APIError.unreachable(.unknown)) }
        guard let status else { return .failure(APIError.invalidResponse(status: 0)) }
        return .success(status)
    }

    // MARK: URLSessionDelegate

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.withLock { deliveredSinceFinish = true }
        guard let key = task.taskDescription else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let waiters = lock.withLock { book.complete(key, taskId: task.taskIdentifier, status: error == nil ? status : nil) }
        let result = Self.result(status: status, error: error)
        for waiter in waiters { waiter.resume(with: result) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = lock.withLock {
            defer {
                eventsHandler = nil
                deliveredSinceFinish = false
            }
            if eventsHandler == nil { eventsFinished = deliveredSinceFinish }
            return eventsHandler
        }
        if let handler { Self.callOnMain(handler) }
    }

    /// UIKit이 준 completion handler라 메인 스레드에서 부른다.
    private static func callOnMain(_ handler: @escaping () -> Void) {
        nonisolated(unsafe) let call = handler
        DispatchQueue.main.async { call() }
    }
}
