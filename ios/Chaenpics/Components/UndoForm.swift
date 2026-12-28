import Observation

/// 한꺼번에 바꾼 것을 되돌리는 시트의 상태.
@MainActor @Observable
final class UndoForm {
    private(set) var isSaving = false
    /// 시트가 내려가는 동안에도 버튼이 눌린다.
    private var isUndone = false
    private(set) var errorMessage: String?
    /// 다시 시도해도 되돌릴 수 없다. 완전히 지우는 중이거나, 라이브의 영상이 이미 지워졌다.
    private(set) var isFinal = false
    /// 되돌리지 못하게 막은 사진의 이름을 늘어놓았다. 작은 확인 창에 담기 길어 시트로 보여준다.
    private(set) var listsPhotos = false
    /// 되돌리지 못하게 막은 사진에 무슨 일이 있었는지. "날짜나 시간을 또 바꾼"
    private let laterChange: String
    private let laterFolderChange: String?

    init(laterChange: String, laterFolderChange: String? = nil) {
        self.laterChange = laterChange
        self.laterFolderChange = laterFolderChange
    }

    var canUndo: Bool { !isSaving && !isUndone && !isFinal }
    /// 되돌렸다. 막힌 사진 시트에서 다시 시도해 성공했으면 실패 알림을 치운다.
    var didUndo: Bool { isUndone }

    /// 되돌렸으면 true. `fileName`은 되돌리지 못하게 막은 사진을 알리는 데 쓴다.
    func undo(with store: () async throws -> Void, fileName: (Photo.ID) -> String?) async -> Bool {
        guard canUndo else { return false }
        isSaving = true
        errorMessage = nil
        listsPhotos = false
        defer { isSaving = false }
        do {
            try await store()
            isUndone = true
            return true
        } catch let partly as PartlyUndone {
            fail(partly, fileName: fileName)
        } catch PhotoRepositoryError.changedLater(let photoIds) {
            listsPhotos = true
            errorMessage = "그 뒤에 \(laterChange) 사진이 \(photoIds.count.photoCountText) 있어 하나도 되돌리지 않았어요\n"
                // 휴지통으로 간 사진은 화면이 이름을 모른다.
                + photoIds.map { fileName($0) ?? "휴지통에 있는 사진" }.joined(separator: "\n")
        } catch PhotoRepositoryError.folderChangedLater {
            // 사진은 그대로라 장 수와 이름을 늘어놓지 않는다.
            errorMessage = "그 뒤에 \(laterFolderChange ?? "폴더가 바뀌어") 하나도 되돌리지 않았어요"
        } catch let changed as FolderDeleter.UndoCountChanged {
            // 다시 시도는 이 수로 보낸다(`FolderDeleter.undo`). 버튼을 다시 누르는 것이 새 수의 확인이다.
            let count = changed.photoCount.photoCountText
            errorMessage = "그사이 되돌릴 사진이 \(count)이 되었어요. 다시 시도하면 \(count)을 되돌려요"
        } catch PhotoRepositoryError.photoPurging {
            isFinal = true
            errorMessage = "완전히 지우는 중인 사진이 있어 되돌릴 수 없어요"
        } catch PhotoRepositoryError.liveVideoErased {
            isFinal = true
            errorMessage = "영상이 이미 지워졌어요. 라이브를 다시 켤 수 없어 되돌리지 않았어요"
        } catch PhotoRepositoryError.tagNameTaken(let tag) {
            errorMessage = "그 뒤에 \(tag.name) 이름을 다른 곳에 써서 되돌리지 않았어요. 그 이름을 먼저 바꿔 주세요"
        } catch is UnsavedTagsError {
            errorMessage = "아직 저장하지 못한 태그가 있어요. 태그를 먼저 저장해야 해서 되돌리지 않았어요. 다시 시도해 주세요"
        } catch {
            errorMessage = "되돌리지 못했어요. 다시 시도해 주세요"
        }
        return false
    }

    /// 한쪽은 되돌렸으니 "하나도"라고 쓰지 않고, 되돌린 쪽과 막힌 쪽을 나눠 알린다.
    private func fail(_ partly: PartlyUndone, fileName: (Photo.ID) -> String?) {
        let done = "\(partly.done) 되돌렸어요. "
        switch partly.error {
        case PhotoRepositoryError.changedLater(let photoIds):
            listsPhotos = true
            errorMessage = done + "그 뒤에 \(laterChange) 사진이 \(photoIds.count.photoCountText) 있어 \(partly.rest) 되돌리지 않았어요\n"
                + photoIds.map { fileName($0) ?? "휴지통에 있는 사진" }.joined(separator: "\n")
        case PhotoRepositoryError.folderChangedLater:
            errorMessage = done + "그 뒤에 \(laterFolderChange ?? "폴더가 바뀌어") \(partly.rest) 되돌리지 않았어요"
        case PhotoRepositoryError.photoPurging:
            isFinal = true
            errorMessage = done + "완전히 지우는 중인 사진이 있어 \(partly.rest) 되돌릴 수 없어요"
        default:
            errorMessage = done + "\(partly.rest) 되돌리지 못했어요. 다시 시도해 주세요"
        }
    }
}

/// 나눠 보내는 되돌리기에서 앞쪽은 되돌렸고 뒤쪽만 막혔다(`PeopleModel.undo`의 얼굴과 태그만 뗀 사진, `TrashFolderRestorer`의 여러 칸).
/// `done`과 `rest`는 조사까지 붙인 말이다. "얼굴은"
struct PartlyUndone: Error {
    let done: String
    let rest: String
    let error: any Error
}
