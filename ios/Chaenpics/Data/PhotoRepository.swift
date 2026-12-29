import UIKit

/// 화면이 사진 데이터를 읽고 바꾸는 유일한 통로. 목데이터인지 서버인지 화면은 모른다.
/// 정렬은 화면마다 달라서 목록의 순서는 약속하지 않는다.
protocol PhotoRepository: OriginalFiles {
    func folders() async throws -> [Folder]
    /// 새로 가져온 사진이 들어오는 폴더. 이름으로 찾으면 이름을 바꿨을 때 놓치므로 저장소가 알려 준다.
    func inboxFolderId() async throws -> Folder.ID
    /// `parentId`가 nil이면 맨 위 폴더로 만든다. 같은 위치에 같은 이름이 있으면
    /// `folderNameTaken`을, 이름이 비었으면 `folderNameEmpty`를 던진다.
    /// 이름은 `Folder.normalizedName(_:)`으로 맞춰 저장하고 비교한다.
    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder
    /// 이름만 바꾼다. 이름 규칙과 던지는 것은 `createFolder`와 같고, 지금 이름과 같으면 바꾸지 않고 그대로 준다.
    /// 받은 편지함은 바꾸지 않는다(서버는 409 `inbox_rename_forbidden`). 되돌리기는 폴더 만들기처럼 없다.
    func renameFolder(_ id: Folder.ID, to name: String) async throws -> Folder
    /// 폴더를 지운다(`mode`). 서버가 쓰는 순간에 다시 센 수가 `confirmed`와 다르면 아무것도 바꾸지 않고
    /// 지금 수를 담아 `folderCountsChanged`를 던진다. 받은 편지함은 `folderNotRemovable`, 없거나 이미 지운 폴더는 `folderNotFound`,
    /// 휴지통으로 보낼 사진 중 지우는 중인 것이 있으면 `photoPurging`이다. 하위 폴더가 올라간 자리에 같은 이름이 있으면 서버가 번호를 붙인다.
    /// 같은 `changeId`로 다시 보내면 다시 지우지 않고 처음 답을 준다. 답에는 사진이 없어 받아 둔 목록은 다음 읽기가 다시 받는다.
    /// `undoChange(id:confirmedCount:)`에 `photoCount`(둘 이상일 때)를 보내 되돌린다.
    func deleteFolder(
        _ id: Folder.ID, mode: FolderDeleteMode, confirmed: FolderCounts, changeId: PhotoChange.ID
    ) async throws -> FolderDeletion
    /// 여행 폴더의 블로그 글 주소를 붙이고 바꾸고 뺀다(`url`이 nil). 붙이기와 바꾸기는 맨 위 `여행` 바로 아래 폴더에서만 되고
    /// 아니면 `folderNotTrip`이다. 빼기는 어느 폴더에서나 된다. 주소가 서버 규칙(`URL(webAddress:)`, 2,000자)에 맞지 않으면
    /// `blogURLInvalid`, 없거나 지운 폴더면 `folderNotFound`다. 같은 `changeId`로 다시 보내면 처음 답을 준다.
    /// `undoChange(id:confirmedCount:)`에 장 수 없이 보내 바로 앞의 주소로 되돌린다. 그 뒤에 주소가 또 바뀌었으면 `folderChangedLater`다.
    func setFolderBlogUrl(_ id: Folder.ID, to url: String?, changeId: PhotoChange.ID) async throws -> FolderBlogChange
    /// 서버에서 새로 받은 폴더 목록의 id. 서버에 닿지 못해 받아 둔 목록만 있으면 nil이다. 받지 않고 지금 가진 것만 본다.
    /// 답을 못 받은 폴더 지우기를 정리할 때(`FolderDeleter.settle`) 받아 둔 옛 목록으로 판단하지 않으려고 쓴다.
    func serverFolderIds() async -> Set<Folder.ID>?
    /// 모든 폴더의 사진. 휴지통에 있는 사진은 뺀다.
    func allPhotos() async throws -> [Photo]
    /// 이 폴더에 바로 들어 있는 사진만 준다. 하위 폴더의 사진과 휴지통에 있는 사진은 뺀다.
    func photos(in folderId: Folder.ID) async throws -> [Photo]
    /// 휴지통에 있는 사진도 준다. `thumbnail(for:size:)`도 같다.
    func photo(id: Photo.ID) async throws -> Photo
    /// 고른 사진의 서버의 지금 값. 휴지통 밖에 있는 것만 준다. 쓰기 직전에 고른 사진이 그 사이 바뀌지 않았는지 볼 때 쓴다.
    /// 다른 읽기는 받아 둔 목록을 주고, 다른 기기가 바꾼 것은 늦게 보일 수 있다(docs/CACHING.md 5-1).
    func currentPhotos(_ photoIds: Set<Photo.ID>) async throws -> [Photo]
    /// 받아 둔 목록을 버리고 서버에서 다시 받는다. 한 장씩 물어서는 확인하지 못하는 쓰기(태그, 롤 전체) 앞에서 부른다.
    func syncLibrary() async throws
    /// 사진 메모와 날짜 메모를 모두 준다. 휴지통에 있는 사진의 메모도 들어 있다.
    func memos() async throws -> [Memo]
    /// 사람과 반려동물까지 모든 태그. 아무 사진에도 붙지 않은 태그도 있다.
    func tags() async throws -> [Tag]
    /// 모든 사진에 붙은 태그. 휴지통에 있는 사진의 태그도 들어 있다.
    func photoTags() async throws -> [PhotoTag]
    /// 모든 사진에 붙인 링크. 휴지통에 있는 사진의 링크도 들어 있다.
    func links() async throws -> [PhotoLink]
    /// 비슷한 사진 묶음. 한 칸으로 겹쳐 보이지 않게 푼 묶음(`stacked`가 false)도 들어 있다.
    func similarGroups() async throws -> [SimilarGroup]
    func similarMembers() async throws -> [SimilarMember]
    /// 모든 사진에서 찾은 얼굴. 휴지통에 있는 사진의 얼굴도 들어 있다.
    /// 벡터가 아직 폰에 오지 않은 얼굴은 `hasEmbedding`이 참이고 `embedding`이 nil이다.
    func faces() async throws -> [Face]
    /// `faces`와 같은 얼굴이되 벡터를 붙이지 않는다. 사진 정보의 얼굴 칸처럼 견주지 않고 보이기만 할 때 쓴다.
    /// 받아 둔 목록에서 읽어 서버에 새로 묻지 않고, 디스크의 벡터를 읽느라 사진 정보가 늦게 열리지 않는다.
    func faceSpots() async throws -> [Face]
    func dismissedSuggestions() async throws -> [DismissedSuggestion]
    /// 사진마다 다른 값으로 한 번에 바꾸고, 되돌릴 수 있게 기록한다. 하나라도 없는 사진이면 아무것도 바꾸지 않는다.
    /// 두 장 이상이면 사용자가 확인한 장 수가 실제 장 수와 같아야 하고, 다르면 `confirmationRequired`를 던진다.
    /// 지우는 중인 사진이 섞여 있으면 `photoPurging`을, 옮길 폴더가 없으면 `folderNotFound`를 던진다.
    /// `changeId`는 보내는 쪽이 정하고, 응답을 받지 못했을 때 다시 보내는 방법은 `editMemo`와 같다.
    func editPhotos(_ edits: [Photo.ID: PhotoEdits], confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> PhotoChange
    /// 사진 한 장의 편집(`edit_json`)을 바꾼다. `editJson`이 nil이면 원래대로다.
    /// `seen`은 편집 화면을 열 때 본 값이다. 서버의 지금 값과 다르면 아무것도 바꾸지 않고 `editConflict`다(docs/PHOTO_EDIT.md 1-5).
    /// 같은 값이어도 늘 기록하고, 되돌리기는 답의 `id`로 한다.
    func saveEdit(_ editJson: String?, of photoId: Photo.ID, seen: String?, changeId: PhotoChange.ID) async throws -> PhotoChange
    /// 휴지통으로 보낸다. 원본 파일은 그대로 있다. 이미 휴지통에 있는 사진은 건너뛰어 버린 시각을 지킨다.
    /// 장 수 확인과 `photoPurging`, `changeId`는 `editPhotos`와 같다.
    /// 비슷한 사진 묶음에서 지울 때는 묶음마다 남길 한 장을 `keeping`으로 함께 보낸다. 서버가 쓰는 순간에 그 사진이 휴지통 밖에 있고
    /// 지울 사진이 모두 그 묶음인지 다시 보고, 아니면 하나도 버리지 않고 `keptPhotoTrashed`, `notInGroup`,
    /// 남길 사진이 없으면 `photoNotFound`를 던진다(api/README "묶음에서 남길 사진"). 목데이터 저장소는 보지 않는다.
    func trashPhotos(
        _ photoIds: Set<Photo.ID>, keeping keptGroups: [KeptGroup], confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TrashChange
    /// 휴지통에 있는 사진 전체와 비우기 상태. 상태는 서버가 혼자 바꾸기도 해서, 휴지통 화면을 열 때와 비운 뒤에 다시 읽는다.
    func trashedPhotos() async throws -> [TrashedPhoto]
    /// 휴지통에 있는 사진. 비우기 상태가 늦어도 되는 곳(새 사진 세기)이 쓴다. 서버 저장소는 받아 둔 목록에서 준다.
    func knownTrashedPhotos() async throws -> [TrashedPhoto]
    /// 휴지통에서 원래 폴더로 되돌린다. 비우기를 기다리던 사진이면 비우기도 취소된다. 이미 휴지통에 없는 사진은 건너뛴다.
    /// 나머지는 `trashPhotos`와 같다. 이것을 `undoChange`로 되돌리면 30일을 처음부터 다시 센다.
    func restorePhotos(_ photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> TrashChange
    /// 라이브 포토의 영상만 끄거나(false) 끈 영상을 다시 켠다(true). 사진은 그대로고, 끈 사진은 보통 사진으로 보인다.
    /// 끈 영상은 30일 동안 다시 켤 수 있고, 그 뒤에는 휴지통 비우기가 영상 파일만 지운다(api/README "영상 끄기").
    /// 라이브가 아니거나 이미 그 상태인 사진은 건너뛴다. 다시 켜려는 사진의 영상이 이미 지워졌으면 아무것도 켜지 않고
    /// `liveVideoErased`를 던진다. 끄기를 `undoChange`로 되돌릴 때도 같다. 나머지는 `trashPhotos`와 같다.
    func setLiveVideo(
        _ isOn: Bool, of photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TrashChange
    /// 30일을 기다리지 않고 완전히 지운다. 되돌릴 수 없다. 화면에서 본 사진의 id와 버린 시각을 보내서, 그 뒤에 복구했다가
    /// 다시 버린 사진은 지우지 않는다. 한 장이어도 확인한 장 수가 필요하다. 거절하면 하나도 지우지 않는다.
    /// 변경 id가 없으니 응답을 받지 못했으면 그대로 다시 보내지 말고 `trashedPhotos`를 먼저 읽는다.
    func purgePhotos(_ deletedAtById: [Photo.ID: Date], confirmedCount: Int) async throws -> PurgeResult
    /// 휴지통의 폴더 칸. 비우기와 30일이 서버에서 바뀌어서 `trashedPhotos`처럼 휴지통을 열 때마다 서버에서 새로 받는다.
    /// 칸에 든 사진은 `trashedPhotos`의 `trashFolderId`로 가린다. 사진이 남았거나 버린 지 30일이 안 된 칸만 온다.
    func trashedFolders() async throws -> [TrashedFolder]
    /// 폴더 칸을 복구한다. 묶음의 폴더를 모두 살리고 그 칸이 버린 사진만 꺼낸다. 꺼낸 사진의 비우기 요청은 취소된다.
    /// 원래 위 폴더가 지워졌으면 살아 있는 가장 가까운 위(없으면 맨 위)로, 같은 이름이 있으면 서버가 번호를 붙인다. 답의 `parentId`와 `name`이 들어간 자리다.
    /// 서버가 쓰는 순간에 센 수가 `confirmed`와 다르면 아무것도 바꾸지 않고 `folderCountsChanged`, 지우는 중인 사진이 있으면 `photoPurging`,
    /// 칸이 이미 없으면 `folderNotFound`다. 같은 `changeId`로 다시 보내면 처음 답을 준다. `undoChange`에 `photoCount`(둘 이상일 때)를 보내 되돌린다.
    func restoreTrashedFolder(
        _ id: Folder.ID, confirmed: FolderCounts, changeId: PhotoChange.ID
    ) async throws -> TrashedFolderRestore
    /// 사진이 남지 않은 폴더 칸을 휴지통에서 뺀다. 칸을 비운 뒤에만 부른다. 폴더는 지운 채 남고 되돌리지 않는다.
    /// 남은 사진이 있으면 `trashFolderNotEmpty`, 칸이 아니거나 이미 뺐으면 `folderNotFound`다.
    func clearTrashedFolder(_ id: Folder.ID) async throws
    /// 사람과 반려동물이 아닌 태그를 임시(`temporary`)로 만든다. 종류가 달라도 같은 이름이 있으면 만들지 않고
    /// 그 태그를 담아 `tagNameTaken`을 던진다. 이름은 폴더처럼 맞춰 저장하고 비교한다.
    func createTag(name: String, kind: Tag.Kind) async throws -> Tag
    /// 고른 사진 모두에 같은 태그를 붙이고(true) 뗀다(false). 적지 않은 태그는 그대로 둔다. 한 번에 `maxTagsPerEdit`개까지다.
    /// 이미 그 상태인 사진은 건너뛰고 기록하지 않는다. 장 수 확인과 `photoPurging`, `changeId`는 `editPhotos`와 같다.
    func editTags(
        _ choices: [Tag.ID: Bool], of photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TagChange
    /// 정리 화면에서 확인한 임시 태그를 없애고, 붙어 있던 사진 모두에서 뗀다. 사진은 지우지 않는다. 휴지통에 있는 사진에서도 뗀다.
    /// `Tag.needsCleanup`에 맞지 않는 태그(30일이 안 됨, 5장 이상)는 `invalidRequest`다.
    /// 확인한 뒤에 태그가 바뀌었거나(이름, 고정 태그가 됨) 붙은 사진이 달라졌으면 하나도 지우지 않고 그 태그들을 담아
    /// `tagsChanged`를 던진다. 없어진 태그는 `tagNotFound`, 지우는 중인 사진이 섞이면 `photoPurging`이다.
    /// 다시 보내는 방법은 `editMemo`와 같다. `undoChange`로 되돌리면 태그와 사진의 연결이 모두 돌아온다.
    /// 그사이에 같은 이름의 태그를 만들었으면 되돌리지 않고 `tagNameTaken`을 던진다.
    func deleteTags(_ confirmed: [TagUse], changeId: PhotoChange.ID) async throws -> TagDeletion
    /// 정리 화면에서 남기기로 한 임시 태그를 고정 태그로 바꾼다. 다시 묻지 않고 "· 임시" 표시도 없어진다.
    /// 이미 고정이면 그대로 두고, 없는 태그면 `tagNotFound`를 던진다. 바꾼 태그를 돌려준다.
    func keepTags(_ tagIds: Set<Tag.ID>) async throws -> [Tag]
    /// 사진이나 하루의 메모 하나를 더하거나 고치거나 없앤다. 사진이 없는 날에도 쓸 수 있다.
    /// `changeId`는 보내는 쪽이 소문자 UUID로 정한다. 응답을 받지 못했으면 같은 id와 같은 내용으로 다시 보낸다.
    /// 이미 저장됐으면 또 바꾸지 않고 지금 값을 준다. 저장소의 에러를 받았으면 저장되지 않은 것이다.
    /// `unchangedFrom`은 고치는 쪽이 본 메모다. 주면 보내기 직전에 받아 둔 메모와 견줘, 다르면 보내지 않고 `AttachmentChangedElsewhere`를 던진다.
    func editMemo(
        _ edit: AttachmentEdit<Memo>, unchangedFrom seen: Memo?, changeId: PhotoChange.ID
    ) async throws -> AttachmentChange<Memo>
    /// 링크 하나를 더하거나 고치거나 없앤다. 하루에는 링크를 달 수 없어 `invalidRequest`다. 다시 보내는 방법은 `editMemo`와 같다.
    func editLink(
        _ edit: AttachmentEdit<PhotoLink>, unchangedFrom seen: PhotoLink?, changeId: PhotoChange.ID
    ) async throws -> AttachmentChange<PhotoLink>
    /// 사람이나 반려동물의 이름만 바꾼다. 같은 종류에서 다른 사람이 쓰는 이름이면 바꾸지 않고 그 태그를 담아 `tagNameTaken`을 던진다.
    func renamePerson(id: Tag.ID, name: String) async throws -> Tag
    /// 사진이 없는 반려동물을 더한다. 같은 이름은 `renamePerson`과 같다.
    func createPet(name: String) async throws -> Tag
    /// 종류가 같은 두 사람을 합친다. `id`의 사진과 얼굴은 모두 `otherId`의 것이 되고 `id`는 없어진다. 휴지통에 있는 사진도 옮긴다.
    /// 장 수 확인과 다시 보내는 방법은 `nameFaces`와 같다. `undoChange`로 되돌리면 두 사람과 각자의 사진이 합치기 전으로 돌아간다.
    /// 그사이에 없어진 사람의 이름을 다른 사람이 쓰면 되돌리지 않고 `tagNameTaken`을 던진다.
    func mergePerson(
        id: Tag.ID, into otherId: Tag.ID, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange
    /// 인물 탭에서 숨기거나 다시 보이게 한다. 사진과 태그는 바꾸지 않는다. 이미 그 상태면 그대로 둔다.
    func setHidden(_ isHidden: Bool, kind: DismissedSuggestion.Kind, targetIds: Set<String>) async throws
    /// 정리 화면에서 다시 추천 안 하기로 한 것. 인물 탭에서 숨긴 것은 `dismissedSuggestions`가 준다.
    func dismissedCleanupItems() async throws -> [DismissedCleanupItem]
    /// 정리 화면에서 다시 추천하지 않거나, 그것을 되돌린다. 사진은 바꾸지 않는다. 같은 요청을 다시 보내도 결과가 같다.
    /// 없는 사진이면 `photoNotFound`, 없는 묶음이면 `invalidRequest`를 던진다.
    func setDismissed(_ isDismissed: Bool, _ id: DismissedCleanupItem.ID) async throws
    /// 찍은 날이 달라진 똑같은 사진(사본)의 짝(`GET /copy-groups`). 휴지통 사진, 다시 추천 안 함으로 한 짝, 같은 비슷한 사진 묶음이나
    /// RAW와 JPEG 묶음에 든 짝은 서버가 뺀다. 아직 이 주소가 없는 서버면 nil이다. 정리 탭에서만 쓴다.
    func copyGroups() async throws -> CopyGroups?
    /// 폰이 찾은 얼굴을 더한다(`POST /faces`). 이미 있는 id는 덮어쓰지 않는다. 같은 사진의 id면 조용히 건너뛰고, 다른 사진의 id면 `skipped`로 준다.
    /// 휴지통에 있는 사진에도 더한다. 없는 사진이 하나라도 있으면 `photoNotFound`, 지우는 중이면 `photoPurging`이고 아무것도 더하지 않는다.
    /// 사진의 값은 바꾸지 않아 장 수를 확인받지 않고 되돌리지 않는다. 답을 못 받으면 새 `changeId`로 다시 보내도 얼굴이 늘지 않는다.
    func addFaces(_ faces: [DetectedFace], changeId: PhotoChange.ID) async throws -> AddedFaces
    /// 폰이 계산한 비슷한 사진 묶음을 올린다(`POST /similar-groups`). `photoIds` 중 한 장이라도 든 자동 묶음은 계산하지 않은 구성원까지
    /// 지우고 `groups`로 바꾼다. 직접 묶거나 손댄 묶음, 다시 추천 안 함으로 한 묶음, 휴지통에 있는 사진은 넣지 않고 `skippedPhotoIds`로 준다.
    /// 없는 사진이 하나라도 있으면 `photoNotFound`, 지우는 중이면 `photoPurging`이고 아무것도 바꾸지 않는다.
    /// 사진의 값은 바꾸지 않아 장 수를 확인받지 않고 되돌리지 않는다. 같은 내용을 새 `changeId`로 다시 보내도 결과가 같다.
    func saveSimilarGroups(_ upload: SimilarUpload, changeId: PhotoChange.ID) async throws -> SavedSimilarGroups
    /// 묶음을 풀거나, 직접 묶거나, 대표를 바꾸거나, 한 장을 뺀다. 사진의 값은 바꾸지 않아 장 수를 확인받지 않는다.
    /// 직접 묶으면 다른 묶음에 있던 사진은 그 묶음에서 빠지고, 한 장 이하만 남은 묶음은 없어진다. 대표 사진은 고른 사진 중에 있어야 한다.
    /// 휴지통에 있는 사진을 묶거나 대표로 삼으면 `photoTrashed`, 그 묶음에 없는 사진이면 `notInGroup`, 없는 묶음이면 `invalidRequest`다.
    /// 다시 보내는 방법은 `editMemo`와 같다. `undoChange(id:confirmedCount: nil)`로 되돌리고, 되돌린 뒤의 묶음은 목록을 다시 읽어 받는다.
    func editSimilar(_ edit: SimilarEdit, changeId: PhotoChange.ID) async throws -> SimilarChange
    /// 폰이 잰 선명도를 쓰고(`POST /photos/blur`) 쓴 값을 준다. 이미 있으면 덮어쓴다. 휴지통에 있는 사진에도 쓴다.
    /// 없는 사진이 하나라도 있으면 그 사진의 `photoNotFound`이고 아무것도 쓰지 않는다. 같은 사진이 두 번 있거나 음수면 `invalidRequest`다.
    /// 사진에서 계산한 값이라 장 수를 확인받지 않고 되돌리지 않는다. 같은 값을 다시 보내도 결과가 같다.
    func saveBlurScores(_ scores: [BlurScore]) async throws -> [BlurScore]
    /// 이름 없는 얼굴에 이름을 붙이고, 그 얼굴이 나온 사진 모두에 태그를 붙인다. `new`의 이름을 쓰는 사람이 있으면 합치지 않고 `tagNameTaken`을 던진다.
    /// 그사이에 이름이 붙은 얼굴이 있으면 `facesChanged`를 던진다. 한 장이어도 사용자가 확인한 장 수가 실제와 같아야 한다.
    /// 다시 보내는 방법은 `editMemo`와 같다. `undoChange`로 되돌리면 얼굴은 다시 이름이 없어지고, 이때 만든 이름은 쓰는 사진이 없으면 함께 없어진다.
    func nameFaces(
        _ faceIds: Set<Face.ID>, as name: PersonName, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange
    /// "이 사람이 아니에요". 그 사람(`tagId`)의 얼굴에서 이름을 떼고, 그 사람의 얼굴이 남지 않는 사진에서 그 사람의 태그를 뗀다.
    /// 얼굴이 없는 사진의 태그는 건드리지 않는다. `confirmedCount`는 얼굴이 나온 사진의 장 수다. 답의 `photoIds`는 태그가 떨어진 사진이다.
    /// 그사이에 다른 이름이 붙었거나 이름이 없어진 얼굴이 있으면 `facesChanged`, 사람이 없으면 `tagNotFound`를 던진다.
    /// 다시 보내는 방법은 `nameFaces`와 같다. `undoChange`로 되돌리면 얼굴에 다시 그 이름이 붙고 뗀 태그가 돌아온다.
    func unnameFaces(
        _ faceIds: Set<Face.ID>, from tagId: Tag.ID, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange
    /// `editPhotos`, `trashPhotos`, `restorePhotos`, `setLiveVideo`, `editTags`, `deleteTags`, `editMemo`, `editLink`, `nameFaces`, `unnameFaces`, `mergePerson`, `editSimilar`, `deleteFolder`, `restoreTrashedFolder`로 바꾼 것을 모두 되돌린다. 그 뒤에 같은 값이 또 바뀐 사진이 있으면 아무것도 되돌리지 않고
    /// `changedLater`를 던진다. `changedLater`, `photoPurging`, `liveVideoErased`, 장 수의 순서로 확인한다.
    func undoChange(id: PhotoChange.ID, confirmedCount: Int?) async throws -> PhotoChange
    /// 내보내기 직전의 사진. 그 사이에 휴지통에 들어갔거나 지워진 사진은 빠지고, 순서는 약속하지 않는다.
    /// 원본 파일은 `copyOriginal(of:to:)`로 받고, 여기서 받은 해시와 맞춰 본다.
    func photosToExport(_ photoIds: Set<Photo.ID>) async throws -> [Photo]
    func exportPresets() async throws -> [ExportPreset]
    /// 이름은 `Folder.normalizedName(_:)`으로 맞춰 저장하고 비교한다. 비었으면 `presetNameEmpty`를 던진다.
    /// 같은 이름이 있으면 `replacing`이 참일 때만 바꾸고, 아니면 `presetNameTaken`을 던진다. 저장한 프리셋을 돌려준다.
    func saveExportPreset(_ preset: ExportPreset, replacing: Bool) async throws -> ExportPreset
    /// 원본 썸네일. 분석, 중복 판별처럼 편집 전 그림이 필요한 곳이 쓴다(docs/PHOTO_EDIT.md 3절).
    func thumbnail(for photoId: Photo.ID, size: ThumbnailSize) async throws -> UIImage
    /// 화면에 보일 썸네일. `editJson`(사진의 `editJson` 그대로)의 돌리기, 자르기, 색 보정을 원본 썸네일에 입힌다.
    /// 편집이 없거나, 그림을 바꾸지 않거나, 앱이 모르는 편집이면 원본 썸네일을 그대로 준다.
    func editedThumbnail(for photoId: Photo.ID, editJson: String?, size: ThumbnailSize) async throws -> UIImage
    /// 곧 보일 사진의 썸네일 파일을 폰에 받아 둔다. 풀지 않는다. 부른 작업이 취소되면 멈추고, 못 받아도 알리지 않는다.
    /// 편집한 사진도 원본 썸네일만 받는다. 편집은 볼 때 폰에서 입힌다.
    func prefetchThumbnail(for photoId: Photo.ID, size: ThumbnailSize) async
    /// 크게 키워 볼 원본을 `decode`로 읽는다. 서버 저장소는 최근 본 원본을 폰에 남겨 같은 사진을 다시 확대할 때 받지 않는다.
    func viewOriginal(of photo: Photo, decode: @Sendable (URL) -> UIImage?) async throws -> UIImage?
    /// 동영상 원본을 다 받기 전에 틀 수 있게 필요한 부분만 읽는 통로. 원본은 읽기만 한다.
    func originalStream(of photo: Photo) -> any OriginalStream
}

extension PhotoRepository {
    /// 벡터를 따로 두지 않는 저장소(목데이터, 시험)는 `faces`가 곧 그 값이다.
    func faceSpots() async throws -> [Face] { try await faces() }
}

extension PhotoRepository {
    /// 목데이터처럼 읽는 값이 곧 서버의 값인 저장소.
    func serverFolderIds() async -> Set<Folder.ID>? { try? Set(await folders().map(\.id)) }
}

extension PhotoRepository {
    func knownTrashedPhotos() async throws -> [TrashedPhoto] { try await trashedPhotos() }
}

extension PhotoRepository {
    /// 조각으로 받을 수 없으면 원본을 먼저 다 받아 둔다. 목데이터 저장소와 테스트가 쓴다.
    func originalStream(of photo: Photo) -> any OriginalStream {
        CopiedOriginalStream(fileExtension: (photo.fileName as NSString).pathExtension) { url in
            try await copyOriginal(of: photo, to: url)
        }
    }
}

extension PhotoRepository {
    /// 목데이터 저장소는 썸네일을 그려서 주니 미리 받을 것이 없다.
    func prefetchThumbnail(for photoId: Photo.ID, size: ThumbnailSize) async {}

    /// 폰에 두지 않는다. 임시 폴더에 받아 읽고 바로 지운다. 목데이터 저장소와 테스트가 쓴다.
    func viewOriginal(of photo: Photo, decode: @Sendable (URL) -> UIImage?) async throws -> UIImage? {
        let url = ZoomedOriginal.directory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.createDirectory(at: ZoomedOriginal.directory, withIntermediateDirectories: true)
        try await copyOriginal(of: photo, to: url)
        return decode(url)
    }
}

extension PhotoRepository {
    /// 폰에 두지 않고 볼 때마다 그린다. 목데이터 저장소와 테스트가 쓴다.
    func editedThumbnail(for photoId: Photo.ID, editJson: String?, size: ThumbnailSize) async throws -> UIImage {
        let original = try await thumbnail(for: photoId, size: size)
        guard case .edited(let edit) = PhotoEdit.read(editJson), edit.changesPicture else { return original }
        guard let image = edit.rendered(original) else { throw PhotoEditRenderFailed() }
        return image
    }
}

/// 편집을 입혀 그리지 못했다. 원본을 대신 보이면 편집한 사진이 조용히 원본으로 보여 실패로 알린다.
struct PhotoEditRenderFailed: Error {}

extension PhotoRepository {
    /// 받아 둔 목록이 없는 저장소(목데이터, 테스트)는 늘 지금 값을 준다.
    func currentPhotos(_ photoIds: Set<Photo.ID>) async throws -> [Photo] {
        try await allPhotos().filter { photoIds.contains($0.id) }
    }

    func syncLibrary() async throws {}
}

extension PhotoRepository {
    /// 다시 보낼 일이 없는 변경. 저장하기 전에 지금 값을 다시 읽어 맞춰 보거나, 같은 값을 또 써도 되는 것이다.
    func editPhotos(_ edits: [Photo.ID: PhotoEdits], confirmedCount: Int?) async throws -> PhotoChange {
        try await editPhotos(edits, confirmedCount: confirmedCount, changeId: PhotoChange.newId())
    }

    func trashPhotos(_ photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> TrashChange {
        try await trashPhotos(photoIds, keeping: [], confirmedCount: confirmedCount, changeId: changeId)
    }

    func editTags(_ choices: [Tag.ID: Bool], of photoIds: Set<Photo.ID>, confirmedCount: Int?) async throws -> TagChange {
        try await editTags(choices, of: photoIds, confirmedCount: confirmedCount, changeId: PhotoChange.newId())
    }
}

extension PhotoChange {
    /// 앱이 정해서 보내는 변경 id. 서버는 소문자로 돌려준다.
    static func newId() -> ID { UUID().uuidString.lowercased() }
}

/// 서버가 한 번에 받는 태그 수.
let maxTagsPerEdit = 20

enum ThumbnailSize: Sendable {
    case small, large

    /// 긴 변의 픽셀 수.
    var maxEdge: Int {
        switch self {
        case .small: 512
        case .large: 1600
        }
    }
}

/// 빈 폴더와 없는 폴더를 화면이 구분할 수 있게, 없는 id는 빈 값 대신 에러로 알린다.
enum PhotoRepositoryError: Error, Equatable {
    case folderNotFound(Folder.ID)
    case folderNameTaken
    case folderNameEmpty
    case tagNameTaken(Tag)
    case tagNameEmpty
    case tagNameTooLong
    case tagNotFound([Tag.ID])
    /// 지우려던 태그가 확인한 뒤에 바뀌었거나 다른 사진에 붙었다. 아무것도 지우지 않았다.
    case tagsChanged([Tag.ID])
    case presetNameEmpty
    case presetNameTaken
    /// 이름을 붙이거나 숨기려는 얼굴이 없어졌거나 이미 이름이 붙었다.
    case facesChanged
    case photoNotFound(Photo.ID)
    case memoNotFound(Memo.ID)
    case memoEmpty
    case memoTooLong
    case linkNotFound(PhotoLink.ID)
    case linkURLInvalid
    /// 같은 변경 id로 다른 내용을 보냈다. 화면이 보내지 않아야 하는 요청이다.
    case changeIdReused
    /// 서버의 400 `invalid_body`. 화면이 보내지 않아야 하는 요청이다.
    case invalidRequest
    case confirmationRequired(targetCount: Int)
    case changeNotFound(PhotoChange.ID)
    case alreadyUndone
    case changedLater([Photo.ID])
    /// 되돌리려는 폴더 지우기 뒤에 올라간 하위 폴더의 이름이나 자리가 바뀌었거나 위 폴더도 지워졌다. 사진은 그대로라 장 수로 알리지 않는다.
    case folderChangedLater([Folder.ID])
    /// 지울 폴더 안의 사진이나 하위 폴더가 확인한 뒤에 바뀌었다. 아무것도 바꾸지 않았다. 지금 수로 다시 확인받는다.
    case folderCountsChanged(FolderCounts)
    /// 받은 편지함은 지울 수 없다.
    case folderNotRemovable
    /// 블로그 글 주소는 맨 위 `여행` 바로 아래 폴더에만 붙인다. 그사이 여행 밖으로 나갔다.
    case folderNotTrip
    /// 서버의 400 `blog_url_invalid`. 화면이 먼저 같은 규칙으로 막는다(`FolderBlogAddress`).
    case blogURLInvalid
    /// 휴지통에서 빼려는 폴더 칸에 사진이 남아 있다. 아무것도 바꾸지 않았다.
    case trashFolderNotEmpty(photoCount: Int)
    /// 휴지통에서 완전히 지우는 중인 사진. 다시 시도해도 바꿀 수 없다.
    case photoPurging([Photo.ID])
    /// 비우려는 사진이 그 사이에 휴지통에서 나갔다.
    case notInTrash([Photo.ID])
    /// 비우려는 사진을 그 사이에 꺼냈다가 다시 버렸다.
    case trashedAgain([Photo.ID])
    /// 비슷한 사진 묶음을 정리할 때 남기려던 사진이 이미 휴지통에 있다. 아무것도 버리지 않았다. 남길 사진을 다시 고른다.
    case keptPhotoTrashed([Photo.ID])
    /// 휴지통에 있는 사진을 묶거나 대표로 삼으려 했다. 아무것도 바꾸지 않았다.
    case photoTrashed([Photo.ID])
    /// 남길 사진과 같은 묶음에 없는 사진이 섞였다. 아무것도 버리지 않았다. 묶음을 다시 읽는다.
    case notInGroup([Photo.ID])
    /// 다시 켜려는 라이브 포토의 영상을 서버가 이미 지웠다(끈 지 30일이 넘음). 아무것도 바꾸지 않았고, 다시 시도해도 같다.
    case liveVideoErased([Photo.ID])
    /// 이 사진들에 앞서 저장하지 못했다고 알린 변경이 남아 있어 이번 변경을 보내지 않았다. 아무것도 바꾸지 않았다.
    /// 남은 변경을 사용자 확인 없이 먼저 보내면, 실패로 알린 휴지통이나 이동이 나중에 몰래 적용된다.
    case pendingChangeNotSent([Photo.ID])
    /// 다시 보낸 이름 붙이기나 합치기가 저장됐는데, 그 사람이 그사이 다른 사람에게 합쳐져 보여줄 사람이 없다.
    /// 저장하지 않았다고 알리면 틀린다. 인물 탭을 다시 읽는다.
    case savedButPersonMerged
    /// 편집 화면을 연 뒤에 다른 곳에서 이 사진의 편집을 바꿨다(409 `edit_conflict`). 아무것도 바꾸지 않았다.
    /// `current`는 서버의 지금 값이다. 다시 보내려면 이 값을 본 값으로 새 변경 id에 담는다.
    case editConflict(Photo.ID, current: String?)
    /// 서버가 아직 편집을 모른다(옛 서버가 `edit_json`, `if_edit_json`을 모르는 키라고 400으로 막음). 아무것도 바꾸지 않았다.
    case editNotSupported
    /// 서버가 편집 값을 받지 않았다(400 `edit_invalid`). 화면이 보내지 않아야 하는 값이다.
    case editInvalid
    /// 동영상의 자른 끝이 서버의 길이(`duration_ms`)보다 길다(409 `trim_out_of_range`). 아무것도 바꾸지 않았다.
    /// 편집 화면은 서버 길이와 파일 길이 중 짧은 쪽까지만 고르게 해서 보통은 나지 않는다(`VideoTrim`).
    case trimOutOfRange(Photo.ID, durationMs: Int?)
    /// 서버가 버킷과 DB의 환경 이름이 맞는지 확인하지 못해 아무것도 지우지 않고 멈췄다(503 `environment_unverified`).
    /// 서버가 답했으니 응답을 못 받은 것과 다르다. 앱이 고칠 수 있는 일이 아니라 서버 설정을 봐야 한다.
    case environmentUnverified
}

/// 화면 하나를 그리려고 여러 목록을 읽는 한 번. 이 안의 읽기에는 저장소가 같은 시점의 값을 준다.
/// 목록을 따로 부르면 그 사이에 캐시가 만료되거나 쓰기가 끼어, 한 화면에 앞뒤 시점이 섞인다(예: 사진은 새 값, 태그는 옛 값).
/// `async let`으로 나눈 읽기도 같은 한 번에 든다. 목데이터 저장소는 늘 한 시점이라 이 표시를 보지 않는다.
final class SnapshotRead: Sendable {
    @TaskLocal static var current: SnapshotRead?

    static func together<Value: Sendable>(_ read: @Sendable () async throws -> Value) async throws -> Value {
        try await $current.withValue(SnapshotRead()) { try await read() }
    }
}

extension PhotoRepository {
    /// 견주지 않고 보낸다. 더하기, 지우기와 앞서 고른 변경을 다시 보낼 때다.
    func editMemo(_ edit: AttachmentEdit<Memo>, changeId: PhotoChange.ID) async throws -> AttachmentChange<Memo> {
        try await editMemo(edit, unchangedFrom: nil, changeId: changeId)
    }

    func editLink(_ edit: AttachmentEdit<PhotoLink>, changeId: PhotoChange.ID) async throws -> AttachmentChange<PhotoLink> {
        try await editLink(edit, unchangedFrom: nil, changeId: changeId)
    }
}
