import SwiftUI

@main
struct ChaenpicsApp: App {
    private let repository: any PhotoRepository

    init() {
        ExportWorkspace.removeLeftovers()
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
    }
}
