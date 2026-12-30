import Foundation

/// 정리 탭 "날짜 추천"의 다시 추천 안 함. 서버의 `dismissed_suggestions`는 분류 목록(api `CLEANUP_KINDS`)에 없는 값을 거절해서,
/// 서버를 바꾸지 않고 이 폰에만 둔다. 다른 기기와 웹에는 나누지 않고, 앱을 지우면 없어진다(다시 추천될 뿐 사진은 그대로다).
/// 사진 id마다 정한 때를 적는다. 목데이터와 서버 사진의 id는 모양이 달라 한곳에 두어도 섞이지 않는다(`HomeLocationStore`처럼).
/// UserDefaults는 스레드에 안전하다(애플 문서). 정리 탭의 목록 읽기가 메인 스레드 밖에서 읽는다.
struct DateSuggestionDismissals: @unchecked Sendable {
    let defaults: UserDefaults
    static let key = "cleanup.dateSuggestion.dismissed"

    static var live: Self { Self(defaults: .standard) }

    /// 읽을 수 없으면 비어 있다.
    var items: [DismissedCleanupItem] {
        let saved = defaults.dictionary(forKey: Self.key) as? [String: Date] ?? [:]
        return saved.map { DismissedCleanupItem(id: .init(kind: .dateSuggestion, targetId: $0.key), dismissedAt: $0.value) }
    }

    /// 여러 장을 한 번에 읽고 쓴다. 한 장씩 동시에 부르면 저마다 옛 사전을 읽고 통째로 다시 써서 서로 덮는다.
    func set(_ isDismissed: Bool, _ photoIds: [Photo.ID], at date: Date) {
        Self.lock.withLock {
            var saved = defaults.dictionary(forKey: Self.key) as? [String: Date] ?? [:]
            for photoId in photoIds { saved[photoId] = isDismissed ? date : nil }
            defaults.set(saved, forKey: Self.key)
        }
    }

    private static let lock = NSLock()
}
