import SwiftUI

@main
struct ChaenpicsApp: App {
    private let repository: any PhotoRepository

    init() {
        do {
            repository = MockPhotoRepository(library: try .load(), trouble: Self.trouble)
        } catch {
            // 앱에 함께 들어 있는 파일이라, 못 읽으면 실행 환경이 아니라 빌드가 잘못된 것이다.
            fatalError("목데이터를 읽지 못했다: \(error)")
        }
    }

    /// UI 테스트가 느리거나 실패하는 저장소를 고른다.
    private static var trouble: MockPhotoRepository.Trouble {
        let environment = ProcessInfo.processInfo.environment
        return MockPhotoRepository.Trouble(
            delay: .seconds(Double(environment["MOCK_DELAY"] ?? "") ?? 0),
            failedReadCount: Int(environment["MOCK_FAILED_READS"] ?? "") ?? 0
        )
    }

    var body: some Scene {
        WindowGroup {
            RootView(repository: repository)
                .tint(Theme.Colors.accent)
        }
    }
}
