import Foundation

/// 서버의 오류 본문. `{"error": "photo_not_found", "photo_ids": [...]}`처럼 `error`로 구분하고
/// 코드마다 함께 오는 값이 다르다(api/README "라우트", "응답을 못 받았을 때", "휴지통 비우기").
struct ServerError: Decodable, Equatable {
    let error: String
    var photoIds: [String]?
    var tagIds: [String]?
    var folderIds: [String]?
    var targetCount: Int?
    /// 폴더를 지우는 요청의 409 `confirmation_required`가 주는 지금 수(`target_count` 대신).
    var photoCount: Int?
    var folderCount: Int?
    var tag: Tag?
    var memoId: String?
    var linkId: String?
    var changeId: String?
    /// 409 `edit_conflict`의 사진마다 지금 편집.
    var photos: [EditNow]?
    /// 400 `invalid_body`에서 어느 값이 틀렸는지.
    var issues: [Issue]?

    struct EditNow: Decodable, Equatable {
        let id: String
        var editJson: String?
        /// 409 `trim_out_of_range`면 서버의 영상 길이.
        var durationMs: Int?
    }

    struct Issue: Decodable, Equatable {
        var path: String?
        var message: String?
    }

    init(error: String) { self.error = error }

    /// 2xx가 아닌 답을 화면이 아는 오류로 옮긴다. 표에 없으면 `APIError.server`로 상태와 코드만 넘긴다.
    static func decode(status: Int, data: Data) -> any Error {
        guard let body = try? APIClient.decoder.decode(ServerError.self, from: data) else {
            return APIError.invalidResponse(status: status)
        }
        return body.repositoryError ?? APIError.server(status: status, code: body.error)
    }

    /// 화면이 이미 다루는 오류로 옮긴다. 함께 와야 할 값이 빠졌으면 nil이다.
    /// 여기 없는 코드(`folder_name_too_long`, `memo_erased`, `list_changed`, `local_only` 등)는
    /// 화면에 받을 자리가 아직 없어서 `APIError.server`로 남긴다. 그 화면을 서버에 붙일 때 더한다.
    var repositoryError: PhotoRepositoryError? {
        switch error {
        case "folder_not_found": folderIds?.first.map { .folderNotFound($0) }
        case "folder_name_taken": .folderNameTaken
        case "folder_name_empty": .folderNameEmpty
        case "folder_not_removable": .folderNotRemovable
        case "folder_not_trip": .folderNotTrip
        case "blog_url_invalid": .blogURLInvalid
        case "trash_folder_not_empty": photoCount.map { .trashFolderNotEmpty(photoCount: $0) }
        case "tag_name_taken": tag.map { .tagNameTaken($0) }
        case "tag_name_empty": .tagNameEmpty
        case "tag_name_too_long": .tagNameTooLong
        case "tag_not_found": tagIds.map { .tagNotFound($0) }
        case "tags_changed": tagIds.map { .tagsChanged($0) }
        // 화면이 고를 때는 지울지 물을 태그였는데 쓰는 순간 서버가 보니 아니다(그사이에 남기기로 했거나 사진이 늘었다).
        // 사용자가 본 태그가 달라진 것이라 `tagsChanged`와 같이 다시 읽고 다시 확인받는다.
        case "not_cleanup_target": tagIds.map { .tagsChanged($0) }
        // `PhotoRepository.setDismissed`의 약속대로 없는 묶음은 `invalidRequest`다. 받는 쪽이 목록을 다시 읽는다.
        case "similar_group_not_found": .invalidRequest
        case "copy_pair_not_found": .invalidRequest
        case "faces_changed": .facesChanged
        // 여러 장이 없어도 화면 오류는 첫 장만 담는다. 받는 쪽은 이 id로 어느 사진이 없는지 고르지 말고 목록을 다시 읽는다.
        // 여러 장을 보내는 쓰기(#14의 쓰기 조각)에서 장마다 알아야 하면 그때 [Photo.ID]로 넓힌다.
        case "photo_not_found": photoIds?.first.map { .photoNotFound($0) }
        case "memo_not_found": memoId.map { .memoNotFound($0) }
        case "memo_empty": .memoEmpty
        case "memo_too_long": .memoTooLong
        case "link_not_found": linkId.map { .linkNotFound($0) }
        case "link_url_invalid": .linkURLInvalid
        case "change_id_reused": .changeIdReused
        // 옛 서버는 편집 칸을 모르는 키라고 거절한다(zod `strictObject`). 앱이 잘못 보낸 것이 아니라 서버를 새로 올려야 한다.
        case "invalid_body": mentionsEdit ? .editNotSupported : .invalidRequest
        case "edit_conflict": photos?.first.map { .editConflict($0.id, current: $0.editJson) }
        case "edit_invalid": .editInvalid
        case "trim_out_of_range": photos?.first.map { .trimOutOfRange($0.id, durationMs: $0.durationMs) }
        case "confirmation_required": confirmationError
        case "change_not_found": changeId.map { .changeNotFound($0) }
        case "already_undone": .alreadyUndone
        // 하루 메모면 사진 id 없이 빈 배열과 `day`가 온다.
        // 폴더 지우기의 되돌리기는 사진 없이 폴더만 막힐 수 있다. 빈 사진 목록을 "바뀐 사진 0장"으로 알리지 않는다.
        case "changed_later" where photoIds?.isEmpty == true && folderIds?.isEmpty == false: folderIds.map { .folderChangedLater($0) }
        case "changed_later": photoIds.map { .changedLater($0) }
        case "photo_purging": photoIds.map { .photoPurging($0) }
        case "not_in_trash": photoIds.map { .notInTrash($0) }
        case "trashed_again": photoIds.map { .trashedAgain($0) }
        case "kept_photo_trashed": photoIds.map { .keptPhotoTrashed($0) }
        case "not_in_group": photoIds.map { .notInGroup($0) }
        case "photo_trashed": photoIds.map { .photoTrashed($0) }
        case "live_video_erased": photoIds.map { .liveVideoErased($0) }
        // 상태 값(지금은 503)이 아니라 코드로 알아본다.
        case "environment_unverified": .environmentUnverified
        default: nil
        }
    }
}

extension ServerError {
    /// 사진을 바꾸는 요청은 `target_count`, 폴더를 지우는 요청은 `photo_count`와 `folder_count`를 준다.
    fileprivate var confirmationError: PhotoRepositoryError? {
        if let targetCount { return .confirmationRequired(targetCount: targetCount) }
        guard let photoCount, let folderCount else { return nil }
        return .folderCountsChanged(FolderCounts(photoCount: photoCount, folderCount: folderCount))
    }

    /// 거절한 까닭에 편집 칸(`edit_json`, `if_edit_json`)이 들어 있는지. 옛 서버의 글은 `Unrecognized key: "if_edit_json"`처럼 온다.
    fileprivate var mentionsEdit: Bool {
        (issues ?? []).contains { issue in
            [issue.path, issue.message].contains { $0?.contains("edit_json") == true }
        }
    }
}

extension Error {
    /// 서버에 닿지 못했거나 서버가 5xx로 답했다. 다시 시도하면 될 수 있다.
    var isUnreachable: Bool {
        switch self as any Error {
        case APIError.unreachable: true
        case APIError.server(let status, _): status >= 500
        case APIError.invalidResponse(let status): status >= 500
        default: false
        }
    }
}
