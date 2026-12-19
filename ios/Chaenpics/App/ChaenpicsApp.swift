import SwiftUI

@main
struct ChaenpicsApp: App {
    private let repository: any PhotoRepository

    init() {
        do {
            repository = MockPhotoRepository(library: try .load())
        } catch {
            // 앱에 함께 들어 있는 파일이라, 못 읽으면 실행 환경이 아니라 빌드가 잘못된 것이다.
            fatalError("목데이터를 읽지 못했다: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView(repository: repository)
                .tint(Theme.Colors.accent)
        }
    }
}
