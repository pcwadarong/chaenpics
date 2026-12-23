import SwiftUI

@main
struct ChaenpicsApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let repository: any PhotoRepository
    private let widgetRefresher: WidgetRefresher?
    /// 폰에서 사진을 계산하는 일꾼. 돌릴 계산이 없거나 단위 테스트가 앱을 띄웠으면 없다.
    private let analysis: AnalysisRunner?
    @Environment(\.scenePhase) private var scenePhase

    init() {
        ExportWorkspace.removeLeftovers()
        let backend: AppBackend
        do {
            backend = try AppBackend(info: Self.info)
            repository = try Self.makeRepository(for: backend)
        } catch {
            // 앱에 함께 들어 있는 파일과 빌드 설정이라, 못 읽으면 실행 환경이 아니라 빌드가 잘못된 것이다.
            fatalError("저장소를 만들지 못했다: \(error)")
        }
        PhotoCheckTask.register(repository: repository)
        widgetRefresher = Self.suppliesWidget ? WidgetRefresher(repository: repository) : nil
        analysis = AnalysisRunner.live(repository: repository, backend: backend)
    }

    /// 단위 테스트가 앱을 띄울 때와 UI 테스트가 느리거나 실패하는 저장소를 고를 때는 위젯 목록을 쓰지 않는다.
    /// 위젯이 읽는 만큼 저장소의 실패 횟수가 줄어 화면이 기다리던 실패가 오지 않는다.
    private static var suppliesWidget: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] == nil && !environment.keys.contains { $0.hasPrefix("MOCK_") }
    }

    private static func makeRepository(for backend: AppBackend) throws -> any PhotoRepository {
        switch backend {
        case .mock:
            return MockPhotoRepository(library: try .load(), trouble: trouble)
        case .http(let baseURL):
            #if LOCAL
            // 업로드가 앱이 꺼진 사이에 끝났으면 iOS가 앱을 다시 띄운다. 그때 결과를 받을 세션과 큐를 여기서 만든다.
            UploadCenter.start(client: APIClient(baseURL: baseURL, login: LocalLogin()))
            return HTTPPhotoRepository(client: APIClient(baseURL: baseURL, login: LocalLogin()))
            #else
            // 진짜 로그인(#18)이 생기기 전에는 서버를 Local 설정 빌드에서만 쓴다.
            fatalError("로그인이 없는 빌드라 서버 저장소를 쓸 수 없다")
            #endif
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
            failedLargeThumbnailCount: count("MOCK_FAILED_LARGE_THUMBNAILS"),
            largeThumbnailDelay: seconds("MOCK_LARGE_THUMBNAIL_DELAY"),
            purgingPhotoIds: ids("MOCK_PURGING_PHOTOS"),
            missingOriginalIds: ids("MOCK_MISSING_ORIGINALS")
        )
    }

    var body: some Scene {
        WindowGroup {
            RootView(repository: repository)
                .tint(Theme.Colors.accent)
        }
        // 열 때는 오늘 목록을, 닫을 때는 앱에서 바꾼 것(휴지통, 즐겨찾기)을 위젯에 넘긴다.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase != .inactive { widgetRefresher?.refresh() }
            // 분석은 앱이 앞에 있을 때만 한다. 뒤로 가면 하던 사진에서 멈추고, 다시 열면 남은 것부터 한다.
            switch phase {
            case .active: analysis?.resume()
            case .background: analysis?.pause()
            default: break
            }
        }
    }
}
