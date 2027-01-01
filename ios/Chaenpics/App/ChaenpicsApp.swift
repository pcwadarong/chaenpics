import SwiftUI

@main
struct ChaenpicsApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let repository: any PhotoRepository
    /// 로그인해야 쓰는 서버에 붙은 빌드에서만 있다. Local 빌드와 목데이터에는 없다.
    private let login: LoginModel?
    private let widgetRefresher: WidgetRefresher?
    /// 폰에서 사진을 계산하는 일꾼. 돌릴 계산이 없거나 단위 테스트가 앱을 띄웠으면 없다.
    private let analysis: AnalysisRunner?
    /// 날짜 바꾸기 시트가 시기를 추천할 때 사진 벡터를 읽는다(`DateSuggestions`). 분석이 쓰는 것과 같은 장부다.
    private let ledger: AnalysisLedger
    @Environment(\.scenePhase) private var scenePhase
    /// 위젯을 누른 주소. 로그인 화면이 떠 있어도 받아 두었다가 앱 화면이 생기면 넘긴다.
    @State private var photoLinkInbox = PhotoLinkInbox()
    /// 설정의 "테마". 창에 걸어 시트와 UIKit 화면까지 같이 바꾼다(`AppTheme.apply`).
    @AppStorage(AppTheme.key) private var theme = AppTheme.defaultTheme

    init() {
        ExportWorkspace.removeLeftovers()
        GridColumns.prepareForTests(environment: ProcessInfo.processInfo.environment)
        let backend: AppBackend
        do {
            backend = try AppBackend(info: Self.info)
            (repository, login) = try Self.makeRepository(for: backend)
        } catch {
            // 앱에 함께 들어 있는 파일과 빌드 설정이라, 못 읽으면 실행 환경이 아니라 빌드가 잘못된 것이다.
            fatalError("저장소를 만들지 못했다: \(error)")
        }
        PhotoCheckTask.register(repository: repository)
        widgetRefresher = Self.suppliesWidget ? WidgetRefresher(repository: repository) : nil
        analysis = AnalysisRunner.live(repository: repository, backend: backend)
        ledger = .standard(for: backend)
    }

    /// 단위 테스트가 앱을 띄울 때와 UI 테스트가 느리거나 실패하는 저장소를 고를 때는 위젯 목록을 쓰지 않는다.
    /// 위젯이 읽는 만큼 저장소의 실패 횟수가 줄어 화면이 기다리던 실패가 오지 않는다.
    private static var suppliesWidget: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] == nil && !environment.keys.contains { $0.hasPrefix("MOCK_") }
    }

    private static func makeRepository(for backend: AppBackend) throws -> (any PhotoRepository, LoginModel?) {
        switch backend {
        case .mock:
            var library = try MockLibrary.load()
            // 화면 시험이 많은 사진에서 손짓을 볼 때만 늘린다.
            try library.addCopies(Int(ProcessInfo.processInfo.environment["MOCK_EXTRA_PHOTOS"] ?? "") ?? 0)
            return (MockPhotoRepository(library: library, trouble: trouble), nil)
        case .http(let baseURL):
            // 분석이 쓰는 장부와 같은 것을 읽는다(`AnalysisLedger.standard`).
            let copyMethod: @Sendable () async -> Int = { await CopyUploader.uploadedMethod(in: .standard(for: backend)) }
            #if LOCAL
            let login: any Login = LocalLogin()
            let repository = HTTPPhotoRepository(client: APIClient(baseURL: baseURL, login: login), copyMethod: copyMethod)
            let model: LoginModel? = nil
            let isSignedIn: @MainActor () -> Bool = { true }
            #else
            // 업로드, 목록, 로그인 화면이 같은 세션을 본다. 401을 받은 쪽이 지우면 로그인 화면으로 돌아간다.
            let session = SessionLogin(store: KeychainTokenStore(server: baseURL))
            let login: any Login = session
            let repository = HTTPPhotoRepository(client: APIClient(baseURL: baseURL, login: login), copyMethod: copyMethod)
            let model: LoginModel? = LoginModel(
                session: session, server: HTTPLoginServer(baseURL: baseURL),
                beforeSignOut: {
                    // 기기 등록 해제는 네트워크라, 벡터를 그 앞에서 지워 그사이 앱이 꺼져도 남지 않게 한다.
                    await repository.forgetFaceVectors { await DeviceRegistrar.shared?.signOut() }
                }
            )
            let isSignedIn: @MainActor () -> Bool = { session.isSignedIn }
            #endif
            // 업로드가 앱이 꺼진 사이에 끝났으면 iOS가 앱을 다시 띄운다. 그때 결과를 받을 세션과 큐를 여기서 만든다.
            UploadCenter.start(client: APIClient(baseURL: baseURL, login: login), isSignedIn: isSignedIn)
            DeviceRegistrar.start(
                client: APIClient(baseURL: baseURL, login: login), environment: try APNsEnvironment(info: Self.info), isSignedIn: isSignedIn
            )
            return (repository, model)
        }
    }

    /// 빌드 설정이 넣은 값. Local 빌드만 실행 환경의 `CHAENPICS_API_BASE_URL`로 서버 주소를 바꾼다.
    /// UI 테스트가 끄고 켤 수 있는 중계 서버(`ServerUITests`)나 다른 포트의 로컬 서버에 붙일 때 쓴다.
    private static var info: [String: Any] {
        var info = Bundle.main.infoDictionary ?? [:]
        #if LOCAL
        if let url = ProcessInfo.processInfo.environment["CHAENPICS_API_BASE_URL"] { info[AppBackend.baseURLKey] = url }
        #endif
        return info
    }

    /// UI 테스트가 느리거나 실패하는 저장소를 고른다.
    private static var trouble: MockPhotoRepository.Trouble {
        let environment = ProcessInfo.processInfo.environment
        let count = { (name: String) in Int(environment[name] ?? "") ?? 0 }
        let seconds = { (name: String) in Duration.seconds(Double(environment[name] ?? "") ?? 0) }
        let ids = { (name: String) in Set((environment[name] ?? "").split(separator: ",").map(String.init)) }
        return MockPhotoRepository.Trouble(
            delay: seconds("MOCK_DELAY"),
            readsBeforeFailure: count("MOCK_READS_BEFORE_FAILURE"),
            failedReadCount: count("MOCK_FAILED_READS"),
            failedEditCount: count("MOCK_FAILED_EDITS"),
            failedPurgeCount: count("MOCK_FAILED_PURGES"),
            failedLargeThumbnailCount: count("MOCK_FAILED_LARGE_THUMBNAILS"),
            largeThumbnailDelay: seconds("MOCK_LARGE_THUMBNAIL_DELAY"),
            conflictingEditCount: count("MOCK_EDIT_CONFLICTS"),
            purgingPhotoIds: ids("MOCK_PURGING_PHOTOS"),
            missingOriginalIds: ids("MOCK_MISSING_ORIGINALS"),
            hasNoCopyGroups: environment["MOCK_NO_COPY_GROUPS"] != nil,
            failsCopyGroups: environment["MOCK_COPY_GROUPS_FAIL"] != nil
        )
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let login {
                    LoginGate(model: login) { RootView(repository: repository) }
                } else {
                    RootView(repository: repository)
                }
            }
            .tint(Theme.Colors.accent)
            .onChange(of: theme, initial: true) { theme.apply() }
            .onOpenURL { photoLinkInbox.receive($0) }
            .environment(photoLinkInbox)
            // 정리 탭이 비슷한 사진을 찾으려고 남은 사진 수를 본다.
            .environment(analysis?.progress)
            .environment(\.analysisLedger, ledger)
            // 로그아웃된 동안 멈춰 둔 업로드를 다시 로그인하면 이어 간다. 서버 푸시를 받을 기기도 다시 등록한다.
            // 분석도 로그아웃하면 멈춘다. 그대로 두면 뒤에서 썸네일을 받는 요청이 401만 받는다.
            .onChange(of: login?.isSignedIn) { _, signedIn in
                if signedIn == true {
                    UploadCenter.shared?.resume()
                    Task { await DeviceRegistrar.shared?.refresh() }
                    if scenePhase == .active { analysis?.resume() }
                } else {
                    DeviceRegistrar.shared?.forget()
                    analysis?.pause()
                }
            }
        }
        // 열 때는 오늘 목록을, 닫을 때는 앱에서 바꾼 것(휴지통, 즐겨찾기)을 위젯에 넘긴다.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase != .inactive { widgetRefresher?.refresh() }
            // 분석은 앱이 앞에 있을 때만 한다. 뒤로 가면 하던 사진에서 멈추고, 다시 열면 남은 것부터 한다.
            switch phase {
            case .active:
                if login?.isSignedIn != false { analysis?.resume() }
                // 지난번 기기 등록이 실패했으면 다시 보낸다. 같은 값이면 보내지 않는다.
                Task { await DeviceRegistrar.shared?.sync() }
            case .background: analysis?.pause()
            default: break
            }
        }
    }
}
