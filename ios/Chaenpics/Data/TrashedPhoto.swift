import Foundation

/// 휴지통에 있는 사진 한 장. 비우기 상태는 서버가 휴지통 목록에서만 준다.
struct TrashedPhoto: Identifiable, Hashable, Sendable {
    let photo: Photo
    let deletedAt: Date
    /// "비우기"를 누른 시각. 요청만 남고, `purgeAfter`가 지난 뒤 다시 보낸 요청이 지운다.
    var purgeRequestedAt: Date?
    /// 이 시각이 지나야 지워진다. 서버가 요청한 때부터 24시간 뒤로 정해서 준다. 요청하지 않았으면 nil이다.
    var purgeAfter: Date?
    /// 지우는 중이라 복구할 수 없다.
    var isPurging = false
    /// 마지막으로 비웠을 때 다 지우지 못한 이유.
    var purgeError: PurgeResult.Reason?
    /// 이 사진이 든 휴지통 폴더 칸의 맨 위 폴더(`TrashedFolder.id`). 낱장으로 버린 사진이면 nil이다.
    var trashFolderId: Folder.ID?

    /// 버린 뒤 서버가 지우기 전까지 머무는 날(`jobs/purgeTrash.ts`). 폴더 칸도 같은 날을 센다.
    static let keepDays: TimeInterval = 30

    var id: Photo.ID { photo.id }
}

/// "비우기"를 한 번 실행한 결과. 네 값을 더하면 요청한 장 수다.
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
    /// 요청한 지 24시간이 지나지 않아 지우지 않은 장 수. 그 전에 복구하면 취소된다.
    var waitingCount = 0
}
