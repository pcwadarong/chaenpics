import Foundation

/// "새 사진으로 저장" 한 번(docs/PHOTO_EDIT.md 5절). 업로드 큐가 사진 앱의 사진(`UploadItem`)과 같은 저장 파일에 따로 들고,
/// 같은 길(`POST /uploads` → R2 → `POST /photos`)로 올린다. 사진 앱의 사진이 아니어서 `UploadItem`에 섞지 않는다.
/// 섞으면 기록된 사진을 근거로 하는 "사진 앱에서 지우기"와 새 사진 세기가 이 사진을 사진 앱의 사진으로 본다.
///
/// ```
/// prepared ─POST /photos, edit_save_id가 같음→ recorded ─태그 옮기기→ saved
///    │                  └ 다름(전부터 있던 사진)→ existing
///    └→ failed(다시 시도하면 prepared) / filesLost
/// ```
struct EditCopy: Identifiable, Hashable, Sendable, Codable {
    /// 이 저장의 `edit_save_id`. 다시 보내도 같은 값이다.
    let id: String
    /// 편집 화면이 들어올 때의 사진. 바탕 사진은 이 저장으로 바뀌지 않는다.
    let basePhotoId: Photo.ID
    /// `files/` 아래 이 저장의 폴더 이름과 그 안의 파일 이름.
    let folder: String
    let original: String
    let thumbSmall: String
    let thumbLarge: String
    let photo: NewPhoto
    /// 아직 옮기지 않은 태그. 서버가 한 요청에 `maxTagsPerEdit`개까지 받아 나눠 두고, 묶음마다 변경 id를 하나씩 정해 둔다.
    /// 답을 못 받아 다시 보내도 같은 id라 두 번 기록되지 않는다.
    var tagBatches: [TagBatch]
    /// 없어진 태그를 빼고 옮겼거나, 서버가 태그 옮기기를 거절했다.
    var tagsDropped = false
    /// 바탕 사진의 HDR 게인맵을 어떻게 했는지. 빠졌으면 저장했다는 알림에 붙여 알린다. 이 칸이 없던 큐는 nil로 읽는다.
    var hdr: EditedImageFile.HDR?
    var state: State

    struct TagBatch: Hashable, Sendable, Codable {
        var tagIds: [Tag.ID]
        var changeId: PhotoChange.ID
    }

    enum State: Hashable, Sendable, Codable {
        /// 그린 파일이 큐 폴더에 있다. 아직 기록하지 않았다.
        case prepared
        /// 이 저장으로 만든 사진이 기록됐다. 남은 태그를 옮긴다. 파일은 지웠다.
        case recorded(photoId: Photo.ID)
        /// 다 끝났다.
        case saved(photoId: Photo.ID)
        /// 같은 바이트의 사진이 전부터 있어 아무것도 쓰지 않았다(받은 사진의 `edit_save_id`가 다름).
        case existing(photoId: Photo.ID, inTrash: Bool)
        /// 다시 시도하면 될 수 있다. 파일은 그대로 두고, 다시 시도하면 `prepared`로 돌아간다.
        case failed(UploadFailure)
        /// 큐 폴더의 파일이 없어졌다. 사진 앱에서 다시 꺼내는 길이 없어 다시 편집해야 한다.
        case filesLost
    }

    /// 아직 할 일이 남아 `run`이 이어서 처리한다.
    var isPending: Bool {
        switch state {
        case .prepared, .recorded: true
        case .saved, .existing, .failed, .filesLost: false
        }
    }

    /// 결과를 알린 뒤 치워도 되는지. 파일을 다 올렸거나 쓸 일이 없어졌다.
    var isFinished: Bool {
        switch state {
        case .saved, .existing, .filesLost: true
        case .prepared, .recorded, .failed: false
        }
    }

    /// 옮길 태그를 서버가 받는 크기로 나눈다.
    static func batches(of tagIds: [Tag.ID]) -> [TagBatch] {
        stride(from: 0, to: tagIds.count, by: maxTagsPerEdit).map { start in
            TagBatch(tagIds: Array(tagIds[start..<min(start + maxTagsPerEdit, tagIds.count)]), changeId: PhotoChange.newId())
        }
    }
}
