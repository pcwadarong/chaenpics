import UIKit

/// 앱에 하나뿐인 업로드 큐를 돌린다. 앱이 켜질 때, 다시 앞으로 올 때, 백그라운드 세션이 앱을 깨울 때 남은 사진을 이어 올린다.
///
/// 큐는 같은 폴더(`queue.json`)를 쓰는 actor라 둘이면 서로 덮어쓴다. 가져오기 화면도 여기의 `queue`를 쓴다.
///
/// ```
/// 앱이 켜짐 ─resume→ run ─PUT은 백그라운드 세션→ 앱이 뒤로 감 → 30초쯤 뒤 run 취소(사진은 꺼낸 단계로 남음)
///                                              │
///      iOS가 PUT을 끝내고 앱을 깨움(꺼졌으면 다시 띄움) ─resume→ run: 남은 파일만 받아 올리고 POST /photos
/// ```
@MainActor
final class UploadCenter {
    /// 앱의 앞뒤 상태와 백그라운드 시간. 앱은 `UIApplication`, 테스트는 가짜를 쓴다.
    @MainActor
    protocol Lifecycle: AnyObject, Sendable {
        var state: UIApplication.State { get }
        func beginBackgroundTask(expiration: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier
        func endBackgroundTask(_ id: UIBackgroundTaskIdentifier)
    }

    /// 서버를 쓰는 빌드에만 있다. 목데이터 빌드에는 올릴 곳이 없다.
    private(set) static var shared: UploadCenter?

    let queue: UploadQueue
    private let uploads: BackgroundUploads
    private let lifecycle: any Lifecycle
    private var running: Task<Void, Never>?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var activeObserver: (any NSObjectProtocol)?
    /// 와이파이 설정을 바꾸는 동안. 옛 설정으로 PUT을 새로 보내지 않게 `resume`을 막는다.
    private var isSwitching = false
    /// 도는 중에 `resume`을 받았다. 지금 run이 뒤에서 사진을 미뤘을 수 있어 끝나면 한 번 더 돈다.
    private var rerunRequested = false

    /// 로그인해야 쓰는 서버에서 지금 로그인돼 있는지. 로그아웃된 채로 돌면 모든 사진이 401을 받는다.
    private let isSignedIn: @MainActor () -> Bool

    init(
        queue: UploadQueue, uploads: BackgroundUploads, lifecycle: any Lifecycle = ApplicationLifecycle(),
        isSignedIn: @escaping @MainActor () -> Bool = { true }
    ) {
        self.queue = queue
        self.uploads = uploads
        self.lifecycle = lifecycle
        self.isSignedIn = isSignedIn
    }

    /// 앱이 켜질 때 한 번 부른다. 백그라운드 세션이 앱을 다시 띄웠을 때도 여기로 온다.
    /// 세션은 여기서 만들어 iOS가 넘길 결과를 받게 하고, 올리기는 앱 델리게이트가 앱을 다 띄운 뒤 `resume`으로 시작한다.
    /// 큐는 이 빌드의 서버(`client.baseURL`) 것만 연다. 백그라운드 세션이 다시 띄운 때도 같은 서버의 큐라 다른 서버의 사진을 이어 올리지 않는다.
    /// 저장소(`HTTPPhotoRepository`)를 만들기 전에 불러야 한다. 서버를 가르기 전의 큐를 옮길 때 캐시에 적힌 지난 서버를 읽는다.
    static func start(client: APIClient, isSignedIn: @escaping @MainActor () -> Bool = { true }) {
        guard shared == nil, let directory = try? UploadQueue.standardDirectory(for: client.baseURL) else { return }
        let uploads = BackgroundUploads.shared
        let center = UploadCenter(
            queue: UploadQueue(
                directory: directory, library: PhotoKitLibrary(), server: HTTPUploadServer(client: client, uploads: uploads)
            ),
            uploads: uploads,
            isSignedIn: isSignedIn
        )
        shared = center
        center.activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { UploadCenter.shared?.resume() }
        }
    }

    /// 남은 사진을 이어 올린다. 이미 도는 중이면 그 run이 끝난 뒤 한 번 더 돈다.
    /// `known`이 비어 있어도 서버가 같은 해시를 `exists`로 알려 겹쳐 올리지 않는다. 사진 앱에서 한 번 더 꺼낼 뿐이다.
    /// 로그아웃돼 있으면 돌지 않는다. 로그인하면 `ChaenpicsApp`이 다시 부른다.
    func resume(known: KnownOriginals = KnownOriginals()) {
        guard !isSwitching, isSignedIn() else { return }
        guard running == nil else {
            rerunRequested = true
            return
        }
        // 앞뒤는 사진을 꺼내다 실패한 그때 본다. 막 뜨는 중(inactive)은 앞이다.
        let lifecycle = lifecycle
        let isInBackground: @Sendable () async -> Bool = { await lifecycle.state == .background }
        // 앱이 뒤로 가도 iOS가 잠시 더 돌게 해 준다. 그 시간이 끝나면 큐를 취소해, 하던 사진을 꺼낸 단계로 남긴다.
        // 시간을 바로 돌려줘야 iOS가 앱을 죽이지 않는다. run이 취소를 받아 끝나기를 기다리지 않는다.
        // 만료가 didBecomeActive보다 늦게 오면 앱은 이미 앞이다. 그때는 취소한 뒤 다시 돌아 앞에서 이어 간다.
        backgroundTask = lifecycle.beginBackgroundTask { [weak self] in
            guard let self else { return }
            rerunRequested = lifecycle.state != .background
            running?.cancel()
            endBackgroundTask()
        }
        let queue = queue
        running = Task { [weak self] in
            do {
                try await queue.open()
                try await queue.run(known: known, isInBackground: isInBackground)
            } catch {
                // 취소, 사진 앱 권한 없음, 백그라운드라 미룬 사진, 로그아웃(401), 깨진 저장 파일. 사진의 단계는 큐가 이미 남겼다.
            }
            self?.finish()
        }
    }

    /// 와이파이 설정이 바뀌었다. 가는 PUT을 멈추고 새 설정으로 다시 보낸다.
    func wifiOnlyChanged() {
        isSwitching = true
        Task {
            while let current = running {
                current.cancel()
                await current.value
            }
            await uploads.cancelAll()
            isSwitching = false
            resume()
        }
    }

    /// 도는 run이 끝날 때까지 기다린다. 테스트가 쓴다.
    func waitUntilIdle() async {
        while let current = running { await current.value }
    }

    private func finish() {
        running = nil
        endBackgroundTask()
        if rerunRequested {
            rerunRequested = false
            resume()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        lifecycle.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

/// 진짜 앱의 앞뒤 상태. `UIApplication.shared`를 쓸 때마다 읽는다.
///
/// `UploadCenter`는 `ChaenpicsApp.init`에서 만들어지는데, 그때는 `UIApplication`이 아직 없어 `shared`가 nil이다.
/// 타입은 nil이 될 수 없다고 적혀 있어 컴파일러가 막지 못하고, 붙잡아 두면 첫 `resume`에서 앱이 죽는다.
@MainActor
final class ApplicationLifecycle: UploadCenter.Lifecycle {
    private let application: @MainActor () -> UIApplication

    init(application: @escaping @MainActor () -> UIApplication = { UIApplication.shared }) {
        self.application = application
    }

    var state: UIApplication.State { application().applicationState }

    func beginBackgroundTask(expiration: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier {
        application().beginBackgroundTask(withName: "upload-queue") { MainActor.assumeIsolated { expiration() } }
    }

    func endBackgroundTask(_ id: UIBackgroundTaskIdentifier) {
        application().endBackgroundTask(id)
    }
}
