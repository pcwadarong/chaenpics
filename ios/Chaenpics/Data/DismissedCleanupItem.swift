import Foundation

/// 정리 화면에서 모아 보여주는 분류. `dismissed_suggestions`의 `kind`로도 저장한다.
/// 서버가 앱보다 먼저 분류를 더할 수 있어서, 서버에서 받을 때 모르는 값의 줄은 건너뛴다(`HTTPLibrary`).
enum CleanupKind: String, CaseIterable, Sendable, Codable {
    case largeVideo = "large_video"
    case similarGroup = "similar_group"
    case screenshot
    case blogWaiting = "blog_waiting"
    case blurry
}

/// `dismissed_suggestions`에서 정리 화면의 "다시 추천 안 함" 한 줄. 인물 탭에서 숨긴 것은 `DismissedSuggestion`이다.
/// 분류마다 따로 남아서, 큰 동영상에서 뺀 영상도 블로그 대기가 30일을 넘으면 그 분류에는 나온다.
struct DismissedCleanupItem: Hashable, Sendable {
    struct ID: Hashable, Sendable {
        let kind: CleanupKind
        /// 비슷한 사진이면 묶음의 id, 나머지는 사진의 id.
        let targetId: String
    }

    let id: ID
    let dismissedAt: Date
}
