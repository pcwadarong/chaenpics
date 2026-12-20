import Foundation

/// 휴지통에 있는 사진 한 장. 비우기 상태는 서버가 휴지통 목록에서만 준다.
struct TrashedPhoto: Identifiable, Hashable, Sendable {
    let photo: Photo
    let deletedAt: Date
    /// "지금 비우기"를 누른 시각. 값이 있는데 사진이 남아 있으면 서버가 다음에 다시 지운다.
    var purgeRequestedAt: Date?
    /// 지우는 중이라 복구할 수 없다.
    var isPurging = false
    /// 마지막으로 비웠을 때 다 지우지 못한 이유.
    var purgeError: PurgeResult.Reason?

    var id: Photo.ID { photo.id }
}

/// "지금 비우기"를 한 번 실행한 결과. 세 값을 더하면 요청한 장 수다.
struct PurgeResult: Hashable, Sendable {
    enum Reason: String, Hashable, Sendable {
        /// 원본이 남아 있다. 올린 지 30일이 안 돼 잠긴 사진이면 잠금이 풀린 뒤 지워진다. 복구할 수 있다.
        case originalRemains = "original_remains"
        /// 지우기 시작한 적이 없는데 원본이 없다. 복구해도 사진 정보만 돌아온다.
        case originalMissing = "original_missing"
        /// 아래 셋은 지우는 중인 상태로 남아 복구할 수 없다.
        case unconfirmed
        case thumbsRemain = "thumbs_remain"
        case recordFailed = "record_failed"
    }

    var purgedIds: Set<Photo.ID> = []
    var failed: [Photo.ID: Reason] = [:]
    /// 요청은 남았지만 이번에 시도하지 않은 장 수. 서버는 한 번에 25장까지 지운다.
    var notAttemptedCount = 0
}
